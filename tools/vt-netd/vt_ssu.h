// Host side of DEC TD/SMP (SSU): up to four terminal sessions over one
// serial line. Protocol engine only: bytes from the terminal go in through
// ssu_input, bytes for the terminal come out of ssu_output, session data
// and events leave through callbacks. Time is passed in (monotonic ms).
//
// Wire format: data for the selected session, commands as
// DC4 <op> <params> FS, params 6-bit + 40h, session IDs 1-based ('A' = 1).
// Data DC1/DC3/DC4 travel as DC4 Q/S/T; bare DC1/DC3 are link XOFF/XON.
//
//   terminal                     host (this engine)
//   DC4 ! @ A B FS   enable  ->
//                            <-  DC4 ! A A B FS      (B: sessions live)
//   DC4 = ! a @ FS   ack     ->
//   DC4 " A US n US FS open  ->
//                            <-  DC4 = " A @ FS, DC4 + A <credits> FS
//   DC4 # A FS       select  ->
//   data for session A       ->
//
// Dialects: VT420 from its traces; VT520 from captures of its ROM. The
// VT520 never starts the handshake: the host probes, and probes again after
// a RIS (seen as an XON while not stopped), which silently disables TD/SMP.
// Wire IDs are the lowest free letter at OPEN time, not session numbers.
#ifndef VT_SSU_H
#define VT_SSU_H

#include <stdint.h>
#include <string>

#define SSU_MAX     4    // most sessions per line
#define SSU_NAME    31   // session name bytes kept
#define SSU_PENDING 16   // commands awaiting a REPORT

#define SSU_DC1 0x11
#define SSU_DC3 0x13
#define SSU_DC4 0x14
#define SSU_FS  0x1C
#define SSU_US  0x1F

enum
{
	SSU_PROBE = '!', SSU_OPEN = '"', SSU_SELECT = '#', SSU_RESET = '*',
	SSU_CREDIT = '+', SSU_VERIFY = '-', SSU_CLOSE = '.', SSU_DISABLE = '/',
	SSU_ZERO = '0', SSU_BREAK = ':', SSU_RESTORE_REQ = ';', SSU_RESTORE = '<',
	SSU_REPORT = '=', SSU_RESTORE_END = '>', SSU_QUERY = '?',
};

struct ssu_dialect
{
	const char *name;
	uint8_t variant;      // PROBE protocol variant
	uint8_t sessions;     // most sessions offered in the PROBE answer
	uint8_t all;          // REPORT parameter of link-wide commands
	uint8_t err;          // REPORT result for a failure ('@' is success)
	uint8_t verify_zero;  // answer VERIFY with ZERO, then fresh credits
	uint8_t open_selects; // terminal OPEN selects the session for its data
	uint16_t retry_ms;    // REPORT timeout
	uint8_t retries;      // resends before the link counts as lost
	uint8_t host_probe;   // the host starts the handshake and re-probes on RIS
	uint8_t probe_max;    // most sessions named in the host's PROBE
	uint8_t empty_us;     // an empty session name is US US, not '@'
};

extern const ssu_dialect ssu_vt420;
extern const ssu_dialect ssu_vt520;

// Callbacks; any may be NULL. sid is 1..SSU_MAX.
struct ssu_ops
{
	void *ctx;
	void (*data)(void *ctx, int sid, const uint8_t *d, int n);
	// Terminal opens a session; return 0 to refuse.
	int (*open)(void *ctx, int sid, const char *name);
	// Session ended by the terminal, a refused host open, or DISABLE.
	void (*close)(void *ctx, int sid, int err);
	// RESET: drop the session's queued data.
	void (*reset)(void *ctx, int sid);
	void (*brk)(void *ctx, int sid);
	// Link enabled (1) or disabled / lost (0). Sessions survive a loss
	// and are offered for restore on the next enable.
	void (*link)(void *ctx, int up);
	// Free bytes the session can take from the terminal now.
	int (*space)(void *ctx, int sid);
};

enum { SSU_L_OFF, SSU_L_PROBING, SSU_L_ENABLING, SSU_L_ON };
enum { SSU_S_CLOSED, SSU_S_OPENING, SSU_S_OPEN };

struct ssu_pending
{
	uint8_t op, param, tries;
	uint64_t t;
	std::string msg;
};

struct ssu_session
{
	int state;
	char name[SSU_NAME + 1];
	uint32_t tx_credit;   // bytes the terminal lets us send
	uint32_t rx_granted;  // bytes we let the terminal send, not yet received
	int zeroing;          // ZERO sent, no grants until its REPORT
	int overrun;          // bytes received beyond the grant
	int want;             // a write was cut short by credits
	uint64_t stall;       // when data started waiting on zero credit
	uint64_t zwin;        // after the terminal's ZERO: credits replace, no data
	std::string txq;      // credited data for the terminal, unescaped
	int restored;         // reopened by the terminal during a restore
};

struct ssu_stats
{
	unsigned bad, unknown, overrun, dropped, retries, lost, reprobe;
};

struct ssu
{
	const ssu_dialect *d;
	ssu_ops ops;
	int link, nsess, restoring;
	int rx_sel, tx_sel, rr;
	int xoff;
	uint8_t peer_variant, peer_max;
	ssu_session s[SSU_MAX + 1];
	ssu_pending pend[SSU_PENDING];
	int npend;
	// parser
	int pst;
	uint8_t op;
	std::string par;
	int par_bad;
	std::string rxd;      // data run for rx_sel, flushed to ops.data
	std::string ctrl;     // commands for the terminal, sent ahead of data
	// host credit policy
	uint32_t grant_max, topup, verify_ms, chunk, zero_ms;
	ssu_stats st;
};

void ssu_init(ssu *s, const ssu_dialect *d, const ssu_ops *ops);
// Bytes from the terminal.
void ssu_input(ssu *s, const uint8_t *d, int n, uint64_t now);
// Up to max bytes for the terminal: commands first, then session data
// round-robin with SELECT on a switch. Returns 0 while the link is XOFF.
int ssu_output(ssu *s, uint8_t *buf, int max);
// Retries, credit top-up, VERIFY of stalled sessions.
void ssu_poll(ssu *s, uint64_t now);
// Data bytes ssu_write takes now for sid (credits not yet queued).
int ssu_room(const ssu *s, int sid);
// Queue session data for the terminal; returns bytes taken.
int ssu_write(ssu *s, int sid, const uint8_t *d, int n);
// Host opens a session (ack via REPORT); sid 0 takes the lowest free one.
// Returns the sid, 0 if none is usable.
int ssu_open(ssu *s, int sid, const char *name, uint64_t now);
// Host ends a session (peer gone); err sends reason 'e'.
void ssu_close(ssu *s, int sid, int err, uint64_t now);
// Host starts the handshake, or asks an enabled terminal to re-enable
// (host restart): a terminal with sessions is asked to restore them, one
// without has its old sessions closed.
void ssu_probe(ssu *s, uint64_t now);
// Host leaves TD/SMP: DISABLE queued for the terminal (no REPORT awaited),
// sessions dropped without callbacks, link off. 0 (nothing queued) unless
// the terminal has enabled.
int ssu_disable(ssu *s);
// Terminal restarted: link off, credits and queues dropped, sessions kept
// for restore.
void ssu_restart(ssu *s);
// Bytes waiting for ssu_output.
int ssu_pending_out(const ssu *s);
int ssu_is_open(const ssu *s, int sid);

// Encodings, exposed for tests.
std::string ssu_cmd(uint8_t op, const std::string &par);
std::string ssu_credits(int sid, unsigned n);
// -1 if malformed.
long ssu_credits_decode(const std::string &par);

#endif
