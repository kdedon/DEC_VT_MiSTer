// MiSTer serial bridge (vt-netd): core serial lines carried over a stream
// ring in DDR3 (docs/vt-net-protocol.md), each line a Hayes modem, a
// telnet answer port, or a raw pipe to TCP or a pty.
#ifndef VT_NET_H
#define VT_NET_H

#include <stdint.h>
#include <stdarg.h>

#define VTN_BASE       0x30500000UL
#define VTN_SIZE       0x10000UL
#define VTN_WORDS      (VTN_SIZE / 8)
#define VTN_MAGIC      0x4C5245535254534DULL  // "MSTRSERL" in memory order
#define VTN_ID         0x444E5456u            // "VTND" in memory order
#define VTN_LAYOUT     1
#define VTN_MAXPORTS   30
#define VTN_RINGS      0x1000u

// header words
#define VTN_W_CORE    0   // core: epoch 7:0, port count 15:8, tag 63:32
#define VTN_W_MODEL   1   // core: model name (default TTYPE answer)
#define VTN_W_ANSWER  5   // vt-netd: epoch answer 7:0, 'VTND' 63:32
#define VTN_W_LAYOUT  6   // core: layout 7:0, ring size code 9:8
#define VTN_W_MAGIC   7   // core: magic
#define VTN_W_BEAT    8   // vt-netd: heartbeat
// port descriptor: word VTN_W_PORT(p) + offset
#define VTN_W_PORT(p) (0x20 + 0x10 * (p))
#define VTN_P_TXWR   0
#define VTN_P_TXRD   1
#define VTN_P_RXWR   2
#define VTN_P_RXRD   3
#define VTN_P_CTLO   4    // core: DTR, RTS, break count 15:8
#define VTN_P_CTLI   5    // vt-netd: DCD, RI, CTS, DSR, break count 15:8
#define VTN_P_MODE   6    // core: mode 2:0, raw TCP listen bit 3
#define VTN_P_LINE   7    // core: rate and framing (display only)
#define VTN_P_GEOM   8    // core: columns 15:0, rows 31:16, no screen 32
#define VTN_P_LABEL  9    // core: label
#define VTN_P_STATE  10   // vt-netd: state, result, sequence, TLS, telnet
#define VTN_P_LISTEN 11   // vt-netd: TCP port listened on
#define VTN_P_TTYPE  12   // vt-netd: peer TTYPE
#define VTN_P_NAWS   13   // vt-netd: peer NAWS
#define VTN_P_SGEOM  14   // core: TD/SMP session 1-4 geometry, words 14-15, 32 bits each

#define VTN_G_NOSCREEN (1ULL << 32)  // no session on this port (e.g. the printer port)

#define VTN_RING_SIZE(code) (1024u << (code))
#define VTN_TX_OFF(p, s) (VTN_RINGS + 2u * (s) * (p))
#define VTN_RX_OFF(p, s) (VTN_RINGS + 2u * (s) * (p) + (s))

// modes
enum { VTN_M_OFF, VTN_M_DIAL, VTN_M_ANSWER, VTN_M_RAW };
#define VTN_M_RAW_TCP 0x08

// core -> vt-netd control bits
#define VTN_CO_DTR 0x01
#define VTN_CO_RTS 0x02
// vt-netd -> core control bits
#define VTN_CI_DCD 0x01
#define VTN_CI_RI  0x02
#define VTN_CI_CTS 0x04
#define VTN_CI_DSR 0x08

// state field
enum { VTN_ST_OFF, VTN_ST_COMMAND, VTN_ST_DIALING, VTN_ST_ONLINE, VTN_ST_ESCAPED,
       VTN_ST_LISTENING, VTN_ST_RINGING, VTN_ST_RAW };
// result field
enum { VTN_RC_OK, VTN_RC_CONNECT, VTN_RC_RING, VTN_RC_NOCARRIER, VTN_RC_ERROR, VTN_RC_NONE = 0xFF };

// Listening address, TCP port base and pty link directory. NULL or a
// negative base keeps the current value.
void vt_net_config(const char *bind, int port_base, const char *pty_dir);
// Most bytes in a port's RX ring while the line's XON/XOFF is in effect
// (16-4096, default 128): about what the core still receives after XOFF.
void vt_net_rx_window(int n);
// TD/SMP session multiplexing on raw lines (docs/networking.md): 1 detects
// the terminal's sessions and serves each on its own pty; 0 (default) never.
void vt_net_ssu(int on);
// Never TD/SMP on the line with this label; -1 when the list is full.
int vt_net_ssu_off(const char *label);
// What a session name opens: "NAME=TARGET", TARGET pty, modem, exec:CMD,
// ssh:[user@]host[:port] or a dial string ([tls:]host[:port][,raw][,noverify]).
// NAME * serves sessions without a name. -1 if malformed or the table (16) is full.
int vt_net_ssu_service(const char *spec);
// The ssh client that ATD ssh: runs (default "ssh", looked up in PATH).
void vt_net_ssh(const char *path);
// TERM for ssh (default vt220); "model" sends the model's name (vt520 ...).
// -1 unless letters, digits, '.', '_', '+', '-'.
int vt_net_ssh_term(const char *name);
// 1 if the window holds a header vt-netd may serve.
int vt_net_valid(volatile uint64_t *w);
// One pass over the window; returns 1 while a ring is served. now_ms is
// monotonic.
int vt_net_service(volatile uint64_t *w, uint64_t now_ms);
// Use this CA file instead of the system bundles.
void vt_net_ca_file(const char *path);
// Log lines (each ends in a newline) go here; NULL restores stdout.
void vt_net_set_log(void (*fn)(const char *fmt, va_list ap));
// Hang up and close everything (sockets, listeners, ptys); forget the epoch.
void vt_net_reset(void);
// Clear the answer and the magic of a header that holds them, so that only
// a live core's rewrite brings the ring back.
void vt_net_purge(volatile uint64_t *w);
// Clean exit: DISABLE to terminals in TD/SMP, vt_net_reset, clear the answer.
void vt_net_stop(volatile uint64_t *w);

#endif
