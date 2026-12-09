// vt-netd inside a bench: the daemon's library (tools/vt-netd/vt_net.cpp)
// serves the serial-bridge window on simulated time, and a scripted peer
// opens the ptys it creates, writes to them and logs what they receive.
#ifndef NETD_HOST_H
#define NETD_HOST_H

#include <cstdint>

// script: peer actions (netd_host.cpp), may be ""; log: the exchange and
// vt-netd's messages; ptys are linked in <log>.pty.
void nd_init(const char* script, const char* log);
// One vt-netd pass and the peer's due actions; call every simulated ms.
void nd_service(volatile uint64_t* w, uint64_t us);
// A byte on the line: dir 0 terminal -> host, 1 host -> terminal.
void nd_line(int dir, uint8_t b, uint64_t us);
// A note in the log.
void nd_note(uint64_t us, const char* what);
void nd_final();

#endif
