// Comm1 on the serial bridge, served by vt-netd inside the bench
// (tb/common/netd_host.cpp).  The core's side of the window as vt_ports
// keeps it: one raw port "comm1" (4 KB rings, model VT520), TX bytes put in
// as the terminal sends them, RX bytes taken no faster than the line (one
// per 10 bits at 9600), header rewritten every 250 ms.
// Same entry points as ssu_host.c, so tb_vt520 (+ssu) and run520 (SSU=)
// take either: ssu_open(script, log), ssu_rx(c, us), ssu_tx(us).
#include "netd_host.h"
#include <cstdint>
#include <cstring>

extern "C" {
void ssu_open(const char* script, const char* log);
void ssu_rx(int c, long long us);
int ssu_tx(long long us);
void ssu_dtr(int on, long long us);
void ssu_final();
}

namespace {

const uint64_t MAGIC = 0x4C5245535254534Dull;
const uint32_t S = 4096;
uint64_t ram[8192];
uint32_t tx_wr, rx_rd;
uint64_t next_us, alive_us;
int dtr = 1;

uint8_t* bytes() { return reinterpret_cast<uint8_t*>(ram); }
const int D = 0x20;

uint64_t s8(const char* s)
{
	uint64_t v = 0;
	memcpy(&v, s, strnlen(s, 8));
	return v;
}

void alive()
{
	ram[6] = 1 | 2 << 8;
	ram[7] = MAGIC;
	ram[0] = 1 | 1 << 8 | s8("DECV") << 32;
}

void service(uint64_t us)
{
	if (us - alive_us >= 250000) { alive(); alive_us = us; }
	nd_service(ram, us);
}

}  // namespace

void ssu_open(const char* script, const char* log)
{
	nd_init(script, log);
	ram[1] = s8("VT520");
	ram[D + 4] = 1;                                   // DTR
	ram[D + 6] = 3;                                   // raw
	ram[D + 7] = 9600 | 8ull << 32 | 1ull << 38;
	ram[D + 8] = 24 << 16 | 80;
	ram[D + 9] = s8("comm1");
	alive();
}

void ssu_rx(int c, long long us)
{
	service(us);
	nd_line(0, uint8_t(c), us);
	if (tx_wr - uint32_t(ram[D + 1]) >= S) { nd_note(us, "TX ring full, byte lost"); return; }
	bytes()[0x1000 + (tx_wr & (S - 1))] = uint8_t(c);
	tx_wr++;
	ram[D + 0] = tx_wr;
}

int ssu_tx(long long us)
{
	service(us);
	if (uint64_t(us) < next_us) return -1;
	const uint32_t wr = uint32_t(ram[D + 2]);
	if (wr == rx_rd) return -1;
	const uint8_t c = bytes()[0x1000 + S + (rx_rd & (S - 1))];
	rx_rd++;
	ram[D + 3] = rx_rd;
	// one character time per byte; an idle line banks at most 1 ms (run520
	// polls once per ms)
	next_us = (next_us + 1000 > uint64_t(us) ? next_us : uint64_t(us) - 1000) + 1042;
	nd_line(1, c, us);
	return c;
}

void ssu_dtr(int on, long long us)
{
	if (on == dtr) return;
	dtr = on;
	ram[D + 4] = on ? 1 : 0;
	nd_note(us, on ? "DTR on" : "DTR off");
}

void ssu_final() { nd_final(); }
