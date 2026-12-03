#pragma once
//LB-MIT
//
// MIT License
//
// Copyright (c) 2026 Till Straumann
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//
//LE-MIT

#include <deque>
#include <queue>
#include <memory>
#include <atomic>
#include <array>
#include <mutex>
#include <condition_variable>
#include <stdexcept>
#include <cstdio>
#include <cstdlib>
#include <chrono>
#include <thread>
#include <string>
#include <type_traits>

// Simple reliable full-duplex link
//
// a) packet integrity is assumed to be checked by lower layer (CRC mismatch should
//    result in the lower layer discarding a packet).
// b) Packets are tagged with sequence numbers ('REQ'); they report to the peer
//    acknowledging ('ACK') the received REQ number.
// c) The sender may send a limited
//       - number of outstanding packets (i.e., not-yet acked packets)
//       - amount of unacked data (optional feature)
// d) If the sender does not receive an ACK for an outstanding REQ then
//    *all* outstanding REQs are retransmitted in their original order.
//    I.e., the receiver is supposed to accept packets strictly in-order.
//    It does not have to handle 'holes' in the sequence and may discard
//    any out-of-sequence packets.
// e) The receiver may 'coalesce' acknowledgements; i.e., it only has
//    to ACK the latest in-sequence REQ it received.
//    When the sender receives an ACK it may remove all cached REQs from
//    the retransmission buffer up to ACK.
// f) Usually, the receiver returns ACK to the sender combined with it's own
//    payload data (associated with it's side's REQ number). This enables
//    full-duplex communication.
//    However, there are certain situations when the receiver has to
//    respond with and ACK even if it does not have any payload data ready
//    to send:
//      - when a new REQ arrives and is accepted then it should immedately
//        be ACKed.
//      - when an out-of-sequence REQ arrives (e.g., retransmission due
//        to timeout on the sender side but which had already been received
//        (e.g., lost or late-arriving ACK on the sender side) then
//        the receiver should immediately respond and ACK the latest REQ
//        received in sequence.
//    In these cases the receiver sends an empty 'ACKONLY' packet which
//    contains no payload data. ACKONLY packets are *not* scheduled for
//    retransmission (if this ACKONLY packet is lost then the sender will
//    eventually retransmit and trigger a new ACKONLY response).

namespace ReliableLink {

enum class MsgType { DATA, ACKONLY, SYN };

// Sequence number (modulo NBITS arithmetic)

template <uint8_t NBITS>
class SeqNo {
private:
	uint8_t val_ {0};

public:
	static constexpr uint8_t MASK = (1<<NBITS) - 1;
	SeqNo() = default;

	SeqNo(uint8_t val) : val_(val & MASK) {}

	SeqNo(const SeqNo &rhs) {
		val_ = rhs.val_;
	}
	SeqNo &operator=(const SeqNo &rhs) {
		val_ = rhs.val_;
		return *this;
	}

	SeqNo &operator=(uint8_t val) {
		val_ = val & MASK;
		return *this;
	}

	// convert to numerical value; DONT
	// provide casting operators to avoid
	// inadvertent conversion in expressions
	// which could hamper the modulo operations!
	// E.g., if 'operator unsigned()' were
	// available then (with SeqNo a,b)
	//    a == b + 1
	// would be ambiguous (and an error)
	uint8_t toU() const { return val_; }

	SeqNo operator-(const SeqNo &rhs) const {
		return SeqNo( (val_ - rhs.val_) & MASK );
	}

	SeqNo operator+(const SeqNo &rhs) const {
		return SeqNo( (val_ + rhs.val_) & MASK );
	}

	SeqNo &operator++() {
		val_ = ((val_ + 1) & MASK);
		return *this;
	}

	SeqNo &operator--() {
		val_ = ((val_ - 1) & MASK);
		return *this;
	}

	bool operator<(const SeqNo &rhs) const {
		return val_ < rhs.val_;
	}
	bool operator>=(const SeqNo &rhs) const {
		return ! (*this < rhs);
	}
	bool operator>(const SeqNo &rhs) const {
		return val_ > rhs.val_;
	}
	bool operator<=(const SeqNo &rhs) const {
		return ! (*this > rhs);
	}
	bool operator==(const SeqNo &rhs) const {
		return val_ == rhs.val_;
	}
	bool operator!=(const SeqNo &rhs) const {
		return ! (*this == rhs);
	}
};

// The 'Link' and 'Channel' templates require a 'MsgWrapper'
// type with properties as outlined in this example:
//
// struct MsgWrapper {
//    // define a (smart) pointer type for payload/user messages.
//    // must obey 'shared_ptr' semantics.
//    using MsgPtr = <user shared pointer type>;
//    // defined a sequence number type (use SeqNo template)
//    using SeqNo  = ReliableLink::SeqNo<user defined number of bits>
//
//    // define the window size; typically this is SeqNo::MASK but
//    // could be smaller
//    static constexpr uint8_t SEQWINSZ = SeqNo::MASK;
//
//    // constructor from a message buffer; MsgWrapper holds an instance
//    // of the payload/user buffer.
//    MsgWrapper(MsgPtr payload);
//    // empty constructor; wrapped user buffer is NULL
//    MsgWrapper();
//    // support copies
//    MsgWrapper(const MsgWrapper &)           = default;
//    MsgWrapper &operator=(const MstWrapper&) = default;
//
//    // yield true/false if the embedded payload pointer is valid/null
//    operator bool() const;
//
//    // extract (a copy of) the shared pointer embedded in the Wrapper
//    MsgPtr   strip();
//
//    // NOTE: caller must determine that operator bool() returns
//    //       true before calling any of the following methods.
//
//    // extract req/ack numbers, window size (#unacked messages the peer may send)
//    // and message type;
//    SeqNo   req() const;
//    SeqNo   ack() const;
//    uint8_t win() const;
//    MsgType typ() const;
//
//    // set req/ack numbers, window size (#unacked messages the peer may send)
//    // and message type;
//    void setReq(const SeqNo &);
//    void setAck(const SeqNo &);
//    void setWin(const uint8_t);
//    void setTyp(MsgType);
//
// };

template <typename MSG_WRAPPER>
class Channel {
public:
	// allocate a new message
	virtual MSG_WRAPPER msgAlloc()   = 0;

	virtual void sndMsg(MSG_WRAPPER) = 0;
	// recvMsg to return nullptr when the channel is shut down;
	// this can be used to terminate RX threads
	virtual MSG_WRAPPER rcvMsg()    = 0;
	virtual ~Channel()        = default;
};


template <typename MSG_WRAPPER, int LDDSZ = -1>
class Link : public std::enable_shared_from_this<Link<MSG_WRAPPER,LDDSZ>> {
protected:
	// SFINAE check for MSG_WRAPPER::SEQWINSZ
	template <typename T>
	struct CHECK_SEQWINSZ {
		// have SEQWINSZ and it is const uint8_t
		template <typename TT>
		static constexpr uint8_t check(decltype(TT::SEQWINSZ), std::is_same<decltype(TT::SEQWINSZ), const uint8_t>) {
			static_assert(TT::SEQWINSZ <= TT::SeqNo::MASK);
			return TT::SEQWINSZ;
		}
		// have SEQWINSZ but it has the wrong type
		template <typename TT>
		static constexpr uint8_t check(decltype(TT::SEQWINSZ), ...) {
			static_assert(std::is_same<decltype(TT::SEQWINSZ), const uint8_t>::value); // SEQWINSZ must be const uint8_t
			return TT::SeqNo::MASK;
		}
		// default -- use SeqNo::MASK
		template <typename TT>
		static constexpr uint8_t check(...) {
			return TT::SeqNo::MASK;
		}
		static constexpr uint8_t value = check<T>(0, std::is_same<const uint8_t, const uint8_t>());
	};
public:
	using MsgWrapper = MSG_WRAPPER;
	using SeqNo      = typename MSG_WRAPPER::SeqNo;
	using ChannelPtr = std::shared_ptr<Channel<MSG_WRAPPER>>;
	using Timeout    = std::chrono::time_point<std::chrono::steady_clock>;

	using Duration   = std::chrono::milliseconds;

	static constexpr const int                    LDDATWINSZ = LDDSZ;
	static constexpr const uint8_t                SEQWINSZ   = CHECK_SEQWINSZ<MSG_WRAPPER>::value;
	static constexpr const size_t                 DATWINSZ   = (LDDATWINSZ >= 0 ? (1<<LDDATWINSZ) : 0);

	struct Config {
		size_t txQSize_     {2};
		size_t rxQSize_     {SEQWINSZ};
		// whether to assume we can throttle the peer
		// by reducing 'rxSpc_'.
		// Note that this does not affect the code extracting
		// the 'txWin_' from received messages. If flow-control
		// is not implemented by the peer then
		// MSG_WRAPPER::win() simply must return SEQWINSZ
		bool   flowControl_ {true};

		Config &txQSize(size_t v) {
			txQSize_ = v;
			return *this;
		}

		Config &rxQSize(size_t v) {
			rxQSize_ = v;
			return *this;
		}

		Config &flowControl(bool v) {
			flowControl_ = v;
			return *this;
		}
	};

protected:
	std::shared_ptr<Link> shared_from_this() {
		return std::enable_shared_from_this<Link>::shared_from_this();
	}

private:
	std::mutex                                    mtx_;
	std::condition_variable                       rexAdj_;
	std::condition_variable                       txRdy_;
	std::condition_variable                       txSpc_;
	std::condition_variable                       rxDat_;
	SeqNo                                         txReq_ { 0 };
	SeqNo                                         txAck_ { 0 };
	SeqNo                                         rxReq_ { 0 };
	SeqNo                                         rxAck_ { 0 };
	uint8_t                                       txWin_ { SEQWINSZ };
	uint8_t                                       rxSpc_ { SEQWINSZ };
	bool                                          rexActive_ { false };
	bool                                          synActive_ { false };
	bool                                          running_ { true };
	std::deque<std::pair<MsgWrapper, Timeout>>    rex_;
	std::deque<MsgWrapper>                        txq_;
	std::deque<MsgWrapper>                        rxq_;
	ChannelPtr                                    chnl_;
	size_t                                        unackedData_ {0};

	Duration                                      rexTimeout_ { std::chrono::milliseconds(100) };
	// ackTimeout_ of zero disables the keep-alive feature (ACKs are periodically sent when
	// there are no data to be transmitted).
	Duration                                      ackTimeout_ { std::chrono::milliseconds(500) };

	const Config                                  config_;

	std::atomic<FILE*>                            debug_ { nullptr };
	std::string                                   debugPrefix_;

	std::atomic<unsigned>                         txDatMsgs_ {0};
	std::atomic<unsigned>                         txRexMsgs_ {0};
	std::atomic<unsigned>                         txAckMsgs_ {0};
	std::atomic<unsigned>                         rxAckMsgs_ {0};
	std::atomic<unsigned>                         rxDatMsgs_ {0};
	std::atomic<unsigned>                         rxDrpMsgs_ {0};
	std::atomic<unsigned>                         maxqfil_   {0};
	std::atomic<unsigned>                         rxMinSpc_  {SEQWINSZ};
	std::atomic<unsigned>                         rxMaxSpc_  {0};

protected:
	void syncUnlocked(bool purgeTx, bool purgeRx) {
		txReq_ = 0; // RW by RX and TX
		txAck_ = 0; // RW by RX, RO by TX
		rxReq_ = 0; // RW by RX, RO by TX, RO by REX
		rxAck_ = 0; // WO by RX, RW by TX, RO by REX
		txWin_ = SEQWINSZ;
		// Do NOT reset 'rexActive_': if the REX thread just has done a retransmission
		// it will lock again and inspect the queue. If we reset rexActive_ here we
		// would create a race: the TX thread runs first it could add new packets to the
		// rex queue which would then be picked up by the REX thread.
		//
		// Just clearing the rex_ queue is enough. In the scenario described above the
		// REX thread would find the queue empty and proceed to reset rexActive_.
		// rexActive_ = false;
		while ( ! rex_.empty() ) {
			rex_.pop_front();
		}

		if ( purgeTx ) {
			while ( ! txq_.empty() ) {
				txq_.pop_front();
			}
			txSpc_.notify_all();
		}
		if ( purgeRx ) {
			while ( ! rxq_.empty() ) {
				rxq_.pop_front();
			}
		}
		// hold off transmitter
		synActive_   = true;
		unackedData_ = 0;
	}

	void sendSyn(MsgWrapper m, std::unique_lock<std::mutex> &l, MsgWrapper *mp = nullptr) {
		m.setTyp( MsgType::SYN );
		m.setReq( txReq_ );
		prepReply(m);
		l.unlock();
		chnl_->sndMsg(m);
		if ( mp ) {
			*mp = msgAlloc();
		}
		l.lock();
	}

	size_t rxQSpace() const {
		size_t spc = config_.rxQSize_ - rxq_.size();
		if ( spc > SEQWINSZ ) {
			spc = SEQWINSZ;
		}
		return spc;
	}

	void prepReply(MsgWrapper m) {
		rxAck_ = rxReq_;
		if ( config_.flowControl_ ) {
			rxSpc_ = rxQSpace();
		}
		if ( rxSpc_ < rxMinSpc_.load(std::memory_order_relaxed) ) {
			rxMinSpc_.store(rxSpc_, std::memory_order_relaxed);
		}
		if ( rxSpc_ > rxMaxSpc_.load(std::memory_order_relaxed) ) {
			rxMaxSpc_.store(rxSpc_, std::memory_order_relaxed);
		}
		m.setAck( rxReq_ );
		m.setWin( rxSpc_ );
	}

public:
	Link(ChannelPtr chnl, const Config &config = Config()) : chnl_(chnl), config_(config) {
	}

	virtual Duration getAckTimeout() const {
		return ackTimeout_;
	}

	virtual void setAckTimeout(Duration d) {
		ackTimeout_ = d;
	}

	virtual Duration getRexTimeout() const {
		return rexTimeout_;
	}

	virtual void setRexTimeout(Duration d) {
		rexTimeout_ = d;
	}

	virtual MsgWrapper msgAlloc() {
       		return chnl_->msgAlloc();
	}

	virtual void shutdown() {
		{
		std::unique_lock<std::mutex> l(mtx_);
		running_ = false;
		}
		rexAdj_.notify_one();
		txSpc_.notify_all();
		txRdy_.notify_all();
		rxDat_.notify_all();
	}

	// prepare for new threads; link must  have been shutdown first
	virtual void reset() {
		std::unique_lock<std::mutex> l(mtx_);
		if ( running_ ) {
			l.unlock();
			fprintf(stderr, "WARNING: Link::reset() ignored - link still running\n");
			return;
		}
		syncUnlocked(true, true);
		running_ = true;
		// new threads may be spawned after this
	}

	// returns nullptr if the link has been shut down
	virtual MsgWrapper pop(Timeout *abs_time = nullptr) {
		MsgWrapper m;
		{
		std::unique_lock<std::mutex> l(mtx_);
		while ( running_ && rxq_.empty() ) {
			if ( abs_time ) {
				if ( std::cv_status::timeout == rxDat_.wait_until(l, *abs_time) ) {
					return m;
				}
			} else {
				rxDat_.wait(l);
			}
		}
		if ( ! running_ ) {
			return MsgWrapper();
		}
		m = rxq_.front();
		rxq_.pop_front();
		}
		// notify TX that rx space has changed
		txRdy_.notify_all();
		return m;
	}

	virtual void send(MsgWrapper m) {
		if ( m ) {
			m.setTyp( MsgType::DATA );
			bool notifyTx = false;
			{
			std::unique_lock<std::mutex> l(mtx_);
			while ( running_ && (txq_.size() >= config_.txQSize_ ) ) {
				txSpc_.wait(l);
			}
			if ( ! running_ ) {
				// silently dump
				return;
			}
			notifyTx = txq_.empty();
			txq_.push_back(m);
			}
			if ( notifyTx ) {
				txRdy_.notify_all();
			}
		}
	}


	// request SYNC with peer (start a new connection).
	// Note that concurrent attempts to sync by both peers
	// may lead to undefined behavior. Usually one station
	// is the 'master' and issues sync() whereas the
	// other station is passive and only synchronizes
	// when requested by the master.
	virtual void sync() {
		MsgWrapper m = msgAlloc();
		std::unique_lock<std::mutex> l(mtx_);
		syncUnlocked(false, true);
		// stop TX
		synActive_ = true;
		while ( synActive_ ) {
			sendSyn(m, l, &m);
			// use txRdy condvar; tx thread is also waiting for synActive_ being deasserted
			txRdy_.wait_until(l, Timeout::clock::now() + rexTimeout_);
		}
	}

	virtual void rxRun() {
		// hold a reference of the shared pointer while running
		// if this method is overridden the subclass may have
		// to acquire another reference to prevent destruction
		auto ref = shared_from_this();

		MsgWrapper m;
		while ( (m = chnl_->rcvMsg()) ) {
			bool wakeRex      = false;
			bool wakeTx       = false;
			bool wakeConsumer = false;
			// syn processing
			if ( MsgType::SYN == m.typ() ) {

				MsgWrapper synMsg = msgAlloc();

				std::unique_lock<std::mutex> l(mtx_);

				if ( synActive_ ) {
					// we issued a SYN and received a reply -- all done
				} else {
					// we received a SYN request; reset and send reply
					syncUnlocked(false, false);
					// synActive_ is now asserted; TX thread cannot send; REX queue is empty
					sendSyn(synMsg, l);
				}
				synActive_ = false;
				l.unlock();
				txRdy_.notify_all(); // possibly, TX thread and syncRequest are waiting
				continue;
			}

			std::unique_lock<std::mutex> l(mtx_);

			if ( synActive_ ) {
				// waiting for SYN reply; ditch everything until we do receive it
				continue;
			}
			// ack processing
			if ( (m.ack() - txAck_) <= (txReq_ - txAck_) ) {
				// OK (normal case); ack is in the retransmission queue
				//
				// if window was full wake transmitter since we're going to make space
				wakeTx  = true;
				// remove anything up to 'm.ack' from the retransmission queue
				while ( ! rex_.empty() && (m.ack() - rex_.front().first.req()) < SEQWINSZ ) {
					// if the retransmission queue was changed; wake the REX thread
					wakeRex       = true;
					if ( DATWINSZ ) {
						// if we use the 'unackedData' window we must wake the tx to recheck if there is space for
						// the next message
						wakeTx        = true;
						unackedData_ -= rex_.front().first.size();
					}
					if ( debug_ ) {
						fprintf(debug_, "%sRX removed REQ %u ACK %u from rex q; unackedData %zu\n", debugPrefix_.c_str(), rex_.front().first.req().toU(), rex_.front().first.ack().toU(), unackedData_);
					}
					rex_.pop_front();
				}
				txAck_ = m.ack();
			} else {
				if ( debug_ ) {
					// a redundant ACK for which we already have removed the retransmission; ignore
					fprintf(debug_, "%sRX Out of order ACK ?? %u, txReq %u, txAck %u\n", debugPrefix_.c_str(), m.ack().toU(), txReq_.toU(), txAck_.toU());
				}
			}
			// update window (even if ACK was ignored)
			if ( m.win() != txWin_ ) {
				wakeTx = true;
				if ( txWin_ == 0 ) {
					wakeRex = true;
				}
				txWin_ = m.win();
			}

			// req processing
			//
			if ( MsgType::ACKONLY == m.typ() ) {
				// Ignore req number of ACKONLY message
				if ( debug_ ) {
					fprintf(debug_, "%sRX ACK MSG r %u a %u; DROP\n", debugPrefix_.c_str(), m.req().toU(), m.ack().toU());
				}
				rxAckMsgs_.fetch_add(1, std::memory_order_relaxed);
			} else {
				if ( m.req() == rxReq_ + 1 ) {
					// New request, received in sequence
					// immediate ACK if necessary
					if ( rxq_.size() < config_.rxQSize_ ) {
						wakeConsumer = rxq_.empty();
						rxq_.push_back(m);
						if ( rxq_.size() > maxqfil_.load( std::memory_order_relaxed) ) {
							maxqfil_.store( rxq_.size(), std::memory_order_relaxed );
						}
						++rxReq_;
						rxDatMsgs_.fetch_add(1, std::memory_order_relaxed);
						wakeTx       = true;
						if ( debug_ ) {
							fprintf(debug_, "%sRX ACCEPT MSG r %u a %u\n", debugPrefix_.c_str(), m.req().toU(), m.ack().toU());
						}
					} else {
						rxDrpMsgs_.fetch_add(1, std::memory_order_relaxed);
						if ( rxQSpace() != rxSpc_ ) {
							wakeTx = true;
						}
						if ( debug_ ) {
							fprintf(debug_, "%sRX DROP MSG r %u a %u\n", debugPrefix_.c_str(), m.req().toU(), m.ack().toU());
						}
					}
				} else {
					// they haven't seen the ack to this? force
					// retransmission of ack immediatelyl
					//
				        rxDrpMsgs_.fetch_add(1, std::memory_order_relaxed);
					rxAck_ = rxReq_ - 1;
					wakeTx = true;
					if ( debug_ ) {
						fprintf(debug_, "%sRX Redundant REQ %u ACK %u; DROP\n", debugPrefix_.c_str(), m.req().toU(), m.ack().toU());
					}
				}
			}
			l.unlock();
			if ( wakeConsumer ) {
				// notify consumer first giving it a chance
				// to readjust the queue size before ack and rxSpc
				// are sent back. If the TX wins in the race for
				// the mutex then instead of an unchanged rxSpc
				// the peer first gets ACK with a reduced window
				// followed by an ACKONLY (or DATA) with the re-opened
				// rxSpc....
				rxDat_.notify_all();
			}
			if ( wakeRex ) {
				rexAdj_.notify_one();
			}
			if ( wakeTx ) {
				txRdy_.notify_all();
			}
		}
	}

	virtual void rexRun() {
		// hold a reference of the shared pointer while running
		// if this method is overridden the subclass may have
		// to acquire another reference to prevent destruction
		auto ref = shared_from_this();

		std::queue<MsgWrapper> q;
		while ( 1 ) {
			MsgWrapper m;
			{
				std::unique_lock<std::mutex> l(mtx_);
				while ( running_ && (rex_.empty() || (Timeout::clock::now() < rex_.front().second) || (txWin_ == 0))) {
					if ( rex_.empty() ) {
						rexAdj_.wait(l);
					} else {
						rexAdj_.wait_until(l, rex_.front().second);
					}
				}
				if ( ! running_ ) {
					break;
				}
				// can only get here if the req_ queue is not empty and the
				// front element's timeout has expired!

				// stop the TX thread from sending and adding to the rex_ queue
				rexActive_     = true;
				SeqNo   rexReq = rex_.front().first.req(); // first REQ to retransmit
				SeqNo   rexLst = rex_.back().first.req();  // last REQ to retransmit
				if ( rexLst - rexReq >= txWin_ ) {
					rexLst = rexReq + txWin_ - 1;
				}
				--rexReq; // re-decrement
				do {
					++rexReq;
					// check if rexReq is still in the retransmission queue; because we unlock
					// while transmission is under way the RX could receive ACKs and modify the queue
					for ( auto it = rex_.begin(); it != rex_.end(); ++it ) {
						if (it->first.req() == rexReq ) {
							MsgWrapper m = it->first;
							// update the ACK field; we may have seen more REQs since
							// sending the original
							prepReply(m);
							if ( debug_ ) {
								fprintf(debug_, "%sREX REQ %u, ACK %u\n", debugPrefix_.c_str(), m.req().toU(), m.ack().toU());
							}
							txRexMsgs_.fetch_add(1, std::memory_order_relaxed);
							l.unlock();
							chnl_->sndMsg(m);
							l.lock();
							// q may have changed;
							for ( it = rex_.begin(); it != rex_.end(); ++it ) {
								if ( it->first.req() == rexReq ) {
									// still there; adjust the timeout
									it->second = Timeout::clock::now() + rexTimeout_;
									if ( debug_ ) {
										fprintf(debug_, "%sREX readjusted timeout REQ %u, ACK %u\n", debugPrefix_.c_str(), it->first.req().toU(), it->first.ack().toU());
									}
									break;
								}
							}
							break;
						}
					}
				} while ( rexReq != rexLst );
				rexActive_ = false;
			}
			txRdy_.notify_all(); // in case they waited for rexActive_ to become false
		}
	}

	virtual void txRun() {
		// hold a reference of the shared pointer while running
		// if this method is overridden the subclass may have
		// to acquire another reference to prevent destruction
		auto ref = shared_from_this();

		MsgWrapper mPreAlloced = msgAlloc();

		while ( 1 ) {
			if ( ! mPreAlloced ) {
				mPreAlloced = msgAlloc();
			}
			std::unique_lock<std::mutex> l(mtx_);
			bool canSend;
			// wait until there is
			//  either
			//    window space AND data in the txq AND retransmissions are not currently being done
			//  OR
			//    ACK needs to be sent
			//
			// Note: it doesn't make sense to send new frames while retransmissions are going on; they would
			//       arrive out of sequence and thus just consume bandwidth!
			while (1) {
				if ( ! running_ ) {
					goto bail;
				}
				// sending not blocked
				canSend = ! rexActive_ && ! synActive_;
				// AND TX window open
				canSend = canSend && ((txReq_ - txAck_) < txWin_);
				// AND there is something to send
				canSend = canSend && ! txq_.empty();
				if ( DATWINSZ ) {
					// AND txdata fits (if DATWINSZ is enabled)
					canSend = canSend && (txq_.front().size() + unackedData_ <= DATWINSZ);
				}
				if ( canSend || (rxReq_ != rxAck_) || (rxQSpace() != rxSpc_) ) {
					break;
				}
				if ( std::chrono::milliseconds(0) == ackTimeout_ ) {
					txRdy_.wait(l);
				} else if ( std::cv_status::timeout == txRdy_.wait_for(l, ackTimeout_ ) ) {
					//printf("Tx run timeout\n");
					break; // send empty ACK
				}
			}
			bool noRex   = false;
			MsgWrapper m;
			if ( ! canSend ) {
				m      = mPreAlloced;
				mPreAlloced.reset();

				m.setTyp( MsgType::ACKONLY );
				// pure ACK messages are not retransmitted
				txAckMsgs_.fetch_add(1, std::memory_order_relaxed);
				noRex  = true;
				if ( debug_ ) {
					fprintf(debug_, "%sTX ACKONLY REQ %u, ACK %u\n", debugPrefix_.c_str(), txReq_.toU(), rxReq_.toU()); // rxReq_ goes into ACK
				}
			} else {
				m      = txq_.front();
				txq_.pop_front();
				// step tx sequency number
				++txReq_;
				txDatMsgs_.fetch_add(1, std::memory_order_relaxed);
				if ( DATWINSZ ) {
					unackedData_ += m.size();
				}
				if ( debug_ ) {
					fprintf(debug_, "%sTX DATA REQ %u, ACK %u\n", debugPrefix_.c_str(), txReq_.toU(), rxReq_.toU()); // rxReq_ goes into ACK
				}
			}
			m.setReq( txReq_ );
			// update rx ACK and WIN
			prepReply(m);
			bool wakeRex = false;
			if ( ! noRex ) {
				// schedule retransmission
				Timeout timeout = Timeout::clock::now() + rexTimeout_;
				wakeRex         = rex_.empty();
				rex_.push_back({m,timeout});
			}
			l.unlock();
			chnl_->sndMsg(m);
			if ( wakeRex ) {
				rexAdj_.notify_one();
			}
			if ( ! noRex ) {
				txSpc_.notify_all();
			}
		}
	bail:
		// avoid 'label at end of compound statement' warnings
		do {} while (0);
	}

	unsigned txDatMsgs() const { return txDatMsgs_.load(std::memory_order_relaxed); }
	unsigned txRexMsgs() const { return txRexMsgs_.load(std::memory_order_relaxed); }
	unsigned txAckMsgs() const { return txAckMsgs_.load(std::memory_order_relaxed); }
	unsigned rxDatMsgs() const { return rxDatMsgs_.load(std::memory_order_relaxed); }
	unsigned rxDrpMsgs() const { return rxDrpMsgs_.load(std::memory_order_relaxed); }
	unsigned rxAckMsgs() const { return rxAckMsgs_.load(std::memory_order_relaxed); }
	unsigned   maxqfil() const { return maxqfil_.load(std::memory_order_relaxed); }
	unsigned  rxMinSpc() const { return rxMinSpc_.load(std::memory_order_relaxed); }
	unsigned  rxMaxSpc() const { return rxMaxSpc_.load(std::memory_order_relaxed); }

	virtual void printStatistics(FILE *f = ::stdout) {
		fprintf(f, "TX messages sent         : %u\n", txDatMsgs());
		fprintf(f, "TX messages retransmitted: %u\n", txRexMsgs());
		fprintf(f, "TX ACK only sent         : %u\n", txAckMsgs());
		fprintf(f, "RX messages received     : %u\n", rxDatMsgs());
		fprintf(f, "RX messages dropped      : %u\n", rxDrpMsgs());
		fprintf(f, "RX ACK only received     : %u\n", rxAckMsgs());
		fprintf(f, "RX MAX queue filled      : %u\n",   maxqfil());
		fprintf(f, "RX MIN space             : %u\n",  rxMinSpc());
		fprintf(f, "RX MAX space             : %u\n",  rxMaxSpc());
	}

	// setting to nullptr disables the feature
	virtual void setDebug(FILE *f = stdout, const std::string &prefix=std::string()) {
		debug_       = f;
		debugPrefix_ = prefix;
	}

};

} // namespace ReliableLink
