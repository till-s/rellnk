#include <ReliableLink.hpp>

//#define DBGPRINTF(args...) do {printf(args);} while (0)
#define DBGPRINTF(args...) do {} while (0)

using namespace ReliableLink;

struct Header {

    using SeqNo = ReliableLink::SeqNo<2>;

	SeqNo   req_;
	SeqNo   ack_;
	MsgType typ_;

};

struct Msg : Header {
	int pld;
	int idx;

};

struct MsgWrapper : public std::shared_ptr<Msg> {
    using SeqNo  = Msg::SeqNo;
    using MsgPtr = MsgWrapper;

	MsgWrapper() = default;

	MsgWrapper(std::shared_ptr<Msg> m) : std::shared_ptr<Msg>(m) {}

	MsgWrapper &operator=(const std::shared_ptr<Msg> &rhs) {
		std::shared_ptr<Msg>::operator=(rhs);
		return *this;
	}

	void setReq(const SeqNo &x) { get()->req_ = x; }
	void setAck(const SeqNo &x) { get()->ack_ = x; }
	void setTyp(MsgType x) { get()->typ_ = x; }

	const SeqNo &req() const { return get()->req_; }
	const SeqNo &ack() const { return get()->ack_; }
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
	bool                            running_;

	SyncQ(size_t qsz) : qsz_(qsz), running_(true) {}

	void shutdown() {
		{
		std::unique_lock<std::mutex> l(mtx_);
		running_ = false;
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
			while ( q_.size() >= qsz_ ) {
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
			while ( q_.empty() && running_ ) {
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
private:
	QPtr                            txq_, rxq_;
	Rand                            rnd_;
public:
	QChannel(QPtr txq, QPtr rxq, int seed) : txq_(txq), rxq_(rxq), rnd_(seed) {
	}

	virtual MsgWrapper msgAlloc() override {
		MsgWrapper m = std::make_shared<Msg>();
		return m;
	}

	virtual void sndMsg(MsgWrapper m) override {
		int32_t r = rnd_();
		DBGPRINTF("random %i\n", r);
		// NOTE: lsbit is not really that random (state size 8) and led to a certain REQ always being dropped!
		if ( true && !!(r & (1<<30)) ) {
			DBGPRINTF("message posted random DROP REQ %u, ACK %u\n", m.req().toU(), m.ack().toU());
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
		printf("Test PASSED\n");
		fflush(stdout);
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

int
main()
{
	QChannel::QPtr aq = std::make_shared<QChannel::QPtr::element_type>(2);
	QChannel::QPtr bq = std::make_shared<QChannel::QPtr::element_type>(2);
	LPtr l1 = std::make_shared<LPtr::element_type>(std::make_shared<QChannel>(aq, bq, 2));
	LPtr l2 = std::make_shared<LPtr::element_type>(std::make_shared<QChannel>(bq, aq, 5));
	std::thread rexTid1( &LPtr::element_type::rexRun, l1 );
	std::thread rxTid1 ( &LPtr::element_type::rxRun,  l1 );
	std::thread txTid1 ( &LPtr::element_type::txRun,  l1 );

	std::thread rexTid2( &LPtr::element_type::rexRun, l2 );
	std::thread rxTid2 ( &LPtr::element_type::rxRun,  l2 );
	std::thread txTid2 ( &LPtr::element_type::txRun,  l2 );

	Checker check1(l1, l2, 123,  100);
	Checker check2(l2, l1, 1023, 100);
	check1.spawn();
	check2.spawn();
	check1.join();
	check2.join();

	for (int i = 10; i < 13; ++i) {
		auto m = l1->msgAlloc();
		m->pld = i;
		l1->send(m);
	}

	fflush(stdout);

	for (int i = 10; i < 13; ++i) {
		auto m = l2->pop();
		if ( m->pld != i ) {
			throw std::runtime_error("Test FAILED - payload mismatch (1)");
		}
		printf("Got SEQ %i\n", m->pld);
		fflush(stdout);
	}

	aq->shutdown();
	bq->shutdown();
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
}
