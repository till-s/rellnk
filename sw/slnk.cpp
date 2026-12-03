#include <ReliableLink.hpp>
#include <getopt.h>

#include <atomic>

#if 0
#define DBGPRINTF(args...) do {printf(args);} while (0)
#else
#define DBGPRINTF(args...) do {} while (0)
#endif

using namespace ReliableLink;

struct Header {

    using SeqNo = ReliableLink::SeqNo<2>;

	SeqNo   req_;
	SeqNo   ack_;
	uint8_t win_;
	MsgType typ_;

};

struct Msg : Header {
	unsigned pld;
	int      idx;

};

struct MsgWrapper : public std::shared_ptr<Msg> {
	using SeqNo  = Msg::SeqNo;
	using MsgPtr = MsgWrapper;
	static constexpr uint8_t SEQWINSZ = 2;

	MsgWrapper() = default;

	MsgWrapper(std::shared_ptr<Msg> m) : std::shared_ptr<Msg>(m) {}

	MsgWrapper &operator=(const std::shared_ptr<Msg> &rhs) {
		std::shared_ptr<Msg>::operator=(rhs);
		return *this;
	}

	void setReq(const SeqNo & x) { get()->req_ = x; }
	void setAck(const SeqNo & x) { get()->ack_ = x; }
	void setWin(const uint8_t x) { get()->win_ = x; }
	void setTyp(MsgType x) { get()->typ_ = x; }

	const SeqNo & req() const { return get()->req_; }
	const SeqNo & ack() const { return get()->ack_; }
	const uint8_t win() const { return get()->win_; }
	MsgType typ()      const { return get()->typ_; }
    size_t size()      const { return get()->pld;  }
};

template <typename T>
struct SyncQ {
	std::deque<T> q_;
	std::condition_variable         txRdy_;
	std::condition_variable         rxRdy_;
	std::mutex                      mtx_;
	size_t                          qsz_;
	bool                            running_{true};
	bool                            txPause_{false};
	bool                            rxPause_{false};

	SyncQ(size_t qsz) : qsz_(qsz) {}

	void txPause(bool val) {
		bool notify;
		{
		std::unique_lock<std::mutex> l(mtx_);
		notify = (txPause_ && !val);
		txPause_ = val;
		}
		if ( notify ) {
			txRdy_.notify_all();
		}
	}

	void rxPause(bool val) {
		bool notify;
		{
		std::unique_lock<std::mutex> l(mtx_);
		notify = (rxPause_ && !val);
		rxPause_ = val;
		}
		if ( notify ) {
			rxRdy_.notify_all();
		}
	}

	void shutdown() {
		{
		std::unique_lock<std::mutex> l(mtx_);
		running_ = false;
		txPause_ = false;
		rxPause_ = false;
		// purge queue; this unblocks 'push' waiting for the queue to drain
		while ( ! q_.empty() ) {
			q_.pop_front();
		}
		}
		txRdy_.notify_all();
		rxRdy_.notify_all();
	}

	void push(T el) {
		bool notifyRx = false;
		{
			std::unique_lock<std::mutex> l(mtx_);
			while ( q_.size() >= qsz_ or txPause_ ) {
				txRdy_.wait(l);
			}
			if ( running_ ) {
				notifyRx = q_.empty();
				q_.push_back(el);
			}
		}
		if ( notifyRx ) {
			// must notify ALL poppers; otherwise there
			// is a race:
			//    - two poppers are blocked
			//    - push item and unblock one popper
			//    - push additional items
			//    - unblocked popper pops one item
			//    => second popper keeps waiting
			rxRdy_.notify_all();
		}
	}

	T pop() {
		bool notifyTx = false;
		T el;
		{
			std::unique_lock<std::mutex> l(mtx_);
			while ( (q_.empty() or rxPause_) && running_  ) {
				rxRdy_.wait(l);
			}
			if ( ! running_ ) {
				return el;
			}
			notifyTx = ( q_.size() >= qsz_ );
			el = q_.front();
			q_.pop_front();
		}
		if ( notifyTx ) {
			// must notify ALL pushers; otherwise there
			// is a race:
			//    - two pushers are blocked
			//    - pop item and unblock one pusher
			//    - pop additional items
			//    - unblocked pusher pushes one item
			//    => second pusher keeps waiting
			txRdy_.notify_all();
		}
		return el;
	}
};

class Rand {
	char                            rstate_[64];
	struct random_data              rnd_;
public:
	Rand(int seed) {
		rnd_.state = nullptr;
		if ( 0 == seed ) {
			seed = 1;
		}
		initstate_r( seed, rstate_, sizeof(rstate_), &rnd_ );
	}

	// 0..2**31 - 1
	int32_t
	operator()() {
		int32_t r;
		if ( random_r( &rnd_, &r ) ) {
			throw std::runtime_error("random_r failure");
		}
		return r;
	}
};

class QChannel : public ReliableLink::Channel<MsgWrapper> {
public:
	using QPtr = std::shared_ptr<SyncQ<MsgWrapper>>;
	enum class DropMode { NONE, RAND, ALL, NTH };
private:
	QPtr                            txq_, rxq_;
	Rand                            rnd_;
	DropMode                        drop_ { DropMode::RAND };
	std::atomic<int>                dropN_{ -1 };
public:
	QChannel(QPtr txq, QPtr rxq, int seed) : txq_(txq), rxq_(rxq), rnd_(seed) {
	}

	DropMode getDropMode() const {
		return drop_;
	}
	
	void     setDropMode(DropMode mode, int val = 0) {
		drop_ = mode;
		if ( DropMode::NTH == drop_ ) {
			dropN_ = val;
		}
	}

	virtual MsgWrapper msgAlloc() override {
		MsgWrapper m = std::make_shared<Msg>();
		return m;
	}

	virtual void rxPause(bool val) {
		// pause TX side of queue
		rxq_->txPause(val);
	}

	virtual void txPause(bool val) {
		txq_->txPause(val);
	}

	virtual void sndMsg(MsgWrapper m) override {
		int32_t r = rnd_();
		DBGPRINTF("random %i\n", r);
		// NOTE: lsbit is not really that random (state size 8) and led to a certain REQ always being dropped!
		if ( dropN_ >= 0 ) {
			// ignore race (value being set right now from other thread)
			--dropN_;
		}
		if ( (DropMode::RAND == drop_ && !!(r & (1<<30))) || (DropMode::ALL == drop_) || ((DropMode::NTH == drop_) && (0 == dropN_)) ) {
			DBGPRINTF("message posted %sDROP REQ %u, ACK %u\n", DropMode::RAND == drop_ ? "random " : "", m.req().toU(), m.ack().toU());
			return; // drop
		}
		DBGPRINTF("message posted REQ %u, ACK %u\n", m.req().toU(), m.ack().toU());
		txq_->push(m);
	}

	virtual MsgWrapper rcvMsg() override {
		MsgWrapper::MsgPtr m = rxq_->pop();
		if ( m ) {
			DBGPRINTF("message popped REQ %u, ACK %u\n", m.req().toU(), m.ack().toU());
		} else {
			DBGPRINTF("message popped SHUTDOWN\n");
		}
		return m;
	}
};

using LPtr = std::shared_ptr<ReliableLink::Link<MsgWrapper,6>>;
using Timeout = LPtr::element_type::Timeout;

class Checker {
	LPtr   ltx_;
	LPtr   lrx_;
	Rand   rndtx_;
	Rand   rndrx_;
	const size_t loops_;
	std::thread  rxTid_;
	std::thread  txTid_;
public:
	Checker(LPtr ltx, LPtr lrx, int seed, size_t loops)
	: ltx_(ltx), lrx_(lrx),
	  rndtx_(seed), rndrx_(seed),
	  loops_(loops) {
	}

private:
	void txRun() {
		for ( size_t i = 0; i < loops_; ++i ) {
			auto m = ltx_->msgAlloc();
			m->pld = (rndtx_() & ((1<<LPtr::element_type::LDDATWINSZ) - 1));
			m->idx = i;
			ltx_->send(m);
		}
	}

	void rxRun() {
		for ( size_t i = 0; i < loops_; ++i ) {
			auto m = lrx_->pop();
			printf("CHECK idx %i\n", m->idx);
			if ( m->pld != (rndrx_() & ((1<<LPtr::element_type::LDDATWINSZ) - 1)) ) {
				throw std::runtime_error("Test FAILED - payload mismatch");
			}
		}
		if ( loops_ > 0 ) {
			printf("Test PASSED\n");
			fflush(stdout);
		}
	}
public:
	void spawn() {
		txTid_ = std::thread(&Checker::txRun, this);  
		rxTid_ = std::thread(&Checker::rxRun, this);
	}

	void join() {
		txTid_.join();
		rxTid_.join();
	}
};

static void usage(const char *nm)
{
	printf("usage: %s [-h] [-l numPingPongLoops] [-r]\n", nm);;
	printf("    -h: this message\n");
	printf("    -r: switch off random packet drops\n");
}

int
main(int argc, char **argv)
{
	int opt;
	int numLoops = 100;
	int *i_p;
	int rv = 1;
	QChannel::DropMode dropMode = QChannel::DropMode::RAND;

	while ( (opt = getopt(argc, argv, "hrl:")) > 0 ) {
		i_p = nullptr;
		switch (opt) {
			case 'h': rv = 0; // fall through
			default: usage(argv[0]);
				return rv;
			case 'r': dropMode = QChannel::DropMode::NONE;
				break;
			case 'l': i_p = &numLoops;
				break;
		}
		if ( i_p && 1 != sscanf(optarg, "%i", i_p)) {
			fprintf(stderr, "ERROR: unable to scan option to arg -%c\n", opt);
			return rv;
		}
	}
	if ( numLoops < 0 ) {
		numLoops = 0;
	}

	QChannel::QPtr q1to2 = std::make_shared<QChannel::QPtr::element_type>(2);
	QChannel::QPtr q2to1 = std::make_shared<QChannel::QPtr::element_type>(2);
	const size_t txQSize1to2 = 2;
	const size_t txQSize2to1 = 5;
	auto c1to2 = std::make_shared<QChannel>(q1to2, q2to1, txQSize1to2);
	auto c2to1 = std::make_shared<QChannel>(q2to1, q1to2, txQSize2to1);
	

	LPtr l1 = std::make_shared<LPtr::element_type>(c1to2);
	LPtr l2 = std::make_shared<LPtr::element_type>(c2to1);
	std::thread rexTid1( &LPtr::element_type::rexRun, l1 );
	std::thread rxTid1 ( &LPtr::element_type::rxRun,  l1 );
	std::thread txTid1 ( &LPtr::element_type::txRun,  l1 );

	std::thread rexTid2( &LPtr::element_type::rexRun, l2 );
	std::thread rxTid2 ( &LPtr::element_type::rxRun,  l2 );
	std::thread txTid2 ( &LPtr::element_type::txRun,  l2 );

	c1to2->setDropMode(dropMode);
	c2to1->setDropMode(dropMode);

	printf("SEQWINSZ: %u\n", l1->SEQWINSZ);

	if ( numLoops > 0 ) {
		Checker check1(l1, l2, 123,  numLoops);
		Checker check2(l2, l1, 1023, numLoops);
		check1.spawn();
		check2.spawn();
		check1.join();
		check2.join();
	}

	// Proceed to test throttling; switch of packet dropping
	c1to2->setDropMode(QChannel::DropMode::NONE);
	c2to1->setDropMode(QChannel::DropMode::NONE);

	l1->sync();

	unsigned rexCnt = l1->txRexMsgs();
	unsigned drpCnt = l2->rxDrpMsgs();

	// fill tx window and queue; the receiver should fill its RX queue and
	// then stop the transmitter. The TX then may still fill its TX queue but
	// be throttled and not send anything.
	for (unsigned i = 10; i < 10 + txQSize1to2 + LPtr::element_type::SEQWINSZ; ++i) {
		auto m = l1->msgAlloc();
		m->pld = i;
		l1->send(m);
	}

	fflush(stdout);

	// sleep a bit

	std::this_thread::sleep_for(std::chrono::seconds(2));

	// at this point the TX should be throttled, hold txQSize1to2 packets and
	// SEQWINSZ packets should be in the receiver's RX queue

	Timeout timeout = Timeout::clock::now() + std::chrono::milliseconds(500);
	for (unsigned i = 10; i < 10 + txQSize1to2 + LPtr::element_type::SEQWINSZ; ++i) {
		auto m = l2->pop(&timeout);
		if ( ! m ) {
			throw std::runtime_error("Test FAILED (timeout) - expected data not received!");
		}
		if ( m->pld != i ) {
			throw std::runtime_error("Test FAILED - payload mismatch (1)");
		}
		printf("Got SEQ %i\n", m->pld);
		fflush(stdout);
	}

	rexCnt = l1->txRexMsgs() - rexCnt;
	drpCnt = l2->rxDrpMsgs() - drpCnt;

	if ( 0 != rexCnt || 0 != drpCnt ) {
		printf("dropped: %u (expected: 0), retransmitted: %u (expected: 0)\n", drpCnt, rexCnt);
		throw std::runtime_error("Test FAILED - TX not properly throttled");
	}

	l1->sync();
	// Test cleanup of REX queue
	// drop second frame but receive one ack
	c1to2->setDropMode(QChannel::DropMode::NTH, 2);
	c2to1->setDropMode(QChannel::DropMode::NONE);
	// stop ACK
	c2to1->txPause(true);
	//l1->setDebug(stdout, "L1: ");
	//l2->setDebug(stdout, "L2: ");
	// fill REX AND TX queue (only then we are sure the packets are actually in the REX queue)
	for (unsigned i = 10; i < 10 + txQSize1to2 + LPtr::element_type::SEQWINSZ; ++i) {
		auto m = l1->msgAlloc();
		m->pld = i;
		l1->send(m);
	}
	// allow ack to pass
	c2to1->txPause(false);
	timeout = Timeout::clock::now() + l1->getRexTimeout()*4;
	for (unsigned i = 10; i < 10 + txQSize1to2 + LPtr::element_type::SEQWINSZ; ++i) {
		auto m = l2->pop(&timeout);
		if ( !m ) {
			throw std::runtime_error("Test FAILED (timeout) - expected data not received!");
		}
		if ( m->pld != i ) {
			throw std::runtime_error("Test FAILED - payload mismatch (1)");
		}
		printf("Got SEQ %i\n", m->pld);
		fflush(stdout);
	}

	q1to2->shutdown();
	q2to1->shutdown();
	l1->shutdown();
	l2->shutdown();

	printf("PING Link Statistics:\n");
	l1->printStatistics();
	printf("PONG Link Statistics:\n");
	l2->printStatistics();

	rexTid1.join();
	rxTid1.join();
	txTid1.join();
	rexTid2.join();
	rxTid2.join();
	txTid2.join();

	printf("All Tests PASSED\n");
	return 0;
}
