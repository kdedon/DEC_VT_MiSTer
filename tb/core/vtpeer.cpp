// vt-netd's side of the serial-bridge ring (S8000_MiSTer
// docs/serial-bridge.md) for tb_core, as its 1 ms poll does it, with an
// echo host on every port that is on: each TX byte comes back in the RX ring.
//
// Checks: magic in word 7 and layout in word 6 (S = 4 KB), a new epoch
// never 0 nor equal to the previous one, word 0 rewritten at least every
// 250 ms, word 0 (port count, tag) and word 1 (model name), mode dial-out
// on the ports that are on, counter distances at most S, DTR in +4.
// +netrx=<text> at +netat=<ms>: also sent to port 0 as if from the host;
// +netrx1=<text> at +netat1=<ms>: to port 1.
// +netbrk=<ms>: one received break on port 0 at that time; "\e" in the
// texts is ESC.
// Geometry (+8 bits 32:0) changes are traced per port; +netgeom=<list>,
// e.g. 80x24,132x24: the sizes port 0 must show from DTR on, in order (0 skipped);
// <list>;<size> also needs port 1's last size to be <size> ("none": no screen).
// The ports' modes must match the bench's (per port: 1 dial-out, 3 raw, 0 off).
// +netfile=<path>: the window is that file, shared with a real vt-netd
// (vt-netd -m <path>); this side then only checks and traces, and counts
// the bytes vt-netd takes from TX and puts in RX.
// +netd=<script> [+netdlog=<log>] (built with NETD=1): vt-netd's library
// serves the window inside the bench on simulated time, with a scripted
// peer on its ptys (tb/common/netd_host.cpp); checks as for +netfile.
// NETPEER lines on stdout trace it; vp_final sums up.
#include "svdpi.h"
#ifdef NETD
#include "netd_host.h"
#endif
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/mman.h>
#include <unistd.h>

namespace {

const uint64_t MAGIC = 0x4C524553'5254534Dull;   // "MSTRSERL"
const uint32_t VTND = 0x444E5456;                 // 'VTND'
const uint32_t TAG = 0x56434544;                  // 'DECV'
uint32_t S = 4096;

uint64_t local_ram[8192];
uint64_t* ram = local_ram;
bool ext;                 // a real vt-netd serves the window
bool netd;                // ... inside the bench
int want_mode[4];
uint32_t rx_rd0[4], beat0;
bool rd0_set[4];
uint64_t n_deliv[4];
bool seen;                // word 0 has had the magic
int epoch = -1, prev_epoch = -1, n_epochs, n_errors;
uint64_t last_w0_ns, max_gap_ns, now;
uint32_t tx_rd[4], rx_wr[4];
uint64_t n_echo[4], n_rx[4];
int dtr[4] = {-1, -1, -1, -1};
int n_dtr[4];
std::string rx_text, rx1_text;
uint64_t rx1_at_ns;
bool rx1_sent;
uint64_t rx_at_ns, brk_at_ns;
bool rx_sent, brk_sent, named;
uint64_t geom[4];
std::string geom_seen[4], geom_want, geom_want1;

uint32_t lo(int w) { return uint32_t(ram[w]); }
uint8_t* bytes() { return reinterpret_cast<uint8_t*>(ram); }

void err(const char* what) {
    n_errors++;
    if (n_errors <= 20) printf("NETPEER error: %s\n", what);
}

int desc(int p) { return 0x20 + 0x10 * p; }
uint32_t ring(int p, bool rx, uint32_t c) { return 0x1000 + 2 * S * p + (rx ? S : 0) + (c & (S - 1)); }

void put_rx(int p, uint8_t b) {
    bytes()[ring(p, true, rx_wr[p])] = b;
    rx_wr[p]++;
    n_rx[p]++;
}

}  // namespace

extern "C" void vp_init(const char* text, long long at_ms, long long brk_ms, const char* geom_list,
                        const char* file, int modes) {
    if (*file) {
        const int fd = open(file, O_RDWR | O_CREAT | O_TRUNC, 0644);
        void* m = fd < 0 || ftruncate(fd, sizeof local_ram) != 0 ? MAP_FAILED
                : mmap(nullptr, sizeof local_ram, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (m == MAP_FAILED) { perror(file); err("window file"); }
        else { ram = static_cast<uint64_t*>(m); ext = true; }
    }
    for (int p = 0; p < 4; p++) want_mode[p] = modes >> 4 * p & 15;
    memset(ram, 0, sizeof local_ram);
    rx_text.clear();
    for (const char* c = text; *c; c++) {
        if (c[0] == '\\' && c[1] == 'e') { rx_text += '\x1b'; c++; }
        else rx_text += *c;
    }
    geom_want = geom_list;
    geom_want1.clear();
    const size_t semi = geom_want.find(';');
    if (semi != std::string::npos) { geom_want1 = geom_want.substr(semi + 1); geom_want.resize(semi); }
    rx_at_ns = uint64_t(at_ms) * 1000000;
    brk_at_ns = brk_ms < 0 ? ~0ull : uint64_t(brk_ms) * 1000000;
    printf("NETPEER %s on the serial-bridge window\n", ext ? "real vt-netd (file)" : "vt-netd model");
}

extern "C" void vp_netd(const char* script, const char* log) {
#ifdef NETD
    nd_init(script, log);
    ext = netd = true;
    printf("NETPEER vt-netd inside the bench\n");
#else
    (void)script; (void)log;
    err("+netd: bench built without NETD=1");
#endif
}

extern "C" void vp_rx1(const char* text, long long at_ms) {
    rx1_text.clear();
    for (const char* c = text; *c; c++) {
        if (c[0] == '\\' && c[1] == 'e') { rx1_text += '\x1b'; c++; }
        else rx1_text += *c;
    }
    rx1_at_ns = uint64_t(at_ms) * 1000000;
}

extern "C" long long vp_rd(int i) { return (long long)ram[i]; }

extern "C" void vp_wr(int i, long long d, char be, long long ns) {
    for (int b = 0; b < 8; b++)
        if (be >> b & 1) ram[i] = (ram[i] & ~(0xffull << 8 * b)) | (uint64_t(d) & 0xffull << 8 * b);
    if (i == 0 && (ram[0] & 0xff) != 0) {
        if (seen && uint64_t(ns) - last_w0_ns > max_gap_ns) max_gap_ns = uint64_t(ns) - last_w0_ns;
        last_w0_ns = uint64_t(ns);
    }
}

extern "C" void vp_poll(long long ns) {
    now = uint64_t(ns);
#ifdef NETD
    if (netd) nd_service(ram, now / 1000);
#endif
    if (ram[7] != MAGIC || (ram[6] & 0xff) != 1) {
        if (seen) err("word 7 lost the magic");
        seen = false;
        return;
    }
    if ((ram[6] >> 8 & 3) != 2) err("ring size not 4 KB");
    S = 1024u << (ram[6] >> 8 & 3);
    if (!seen) {
        seen = true;
        last_w0_ns = now;
    }
    if (now - last_w0_ns > 250000000ull + 1000000ull) err("word 0 not rewritten for 250 ms");
    const int e = int(ram[0] & 0xff);
    const int np = int(ram[0] >> 8 & 0xff);
    if (e != epoch) {
        if (e == 0 || e == prev_epoch) err("epoch 0 or repeated");
        prev_epoch = epoch;
        epoch = e;
        n_epochs++;
        char name[9] = {};
        memcpy(name, &ram[1], 8);
        printf("NETPEER %.3f ms: epoch %d, %d ports, model \"%s\"\n", now / 1e6, e, np, name);
        if (strcmp(name, "VT420") != 0) err("model name");
        if (np != 2) err("port count");
        if (uint32_t(ram[0] >> 32) != TAG) err("core tag");
        named = true;
        for (int p = 0; p < np && p < 4; p++) {
            const int b = desc(p);
            tx_rd[p] = lo(b);
            rx_wr[p] = lo(b + 3);
            if (ext) continue;
            ram[b + 1] = lo(b);
            ram[b + 2] = lo(b + 3);
            ram[b + 5] = 0;
            for (int w = 10; w < 14; w++) ram[b + w] = 0;
        }
        if (!ext) ram[5] = uint64_t(VTND) << 32 | uint64_t(e);
        beat0 = uint32_t(ram[8]);
    }
    if (ext) {
        static bool answered;
        if (!answered && ram[5] == (uint64_t(VTND) << 32 | uint64_t(e))) {
            answered = true;
            printf("NETPEER %.3f ms: vt-netd answered epoch %d\n", now / 1e6, e);
        }
    } else ram[8] = uint32_t(ram[8] + 1);
    for (int p = 0; p < np && p < 4; p++) {
        const int b = desc(p);
        const int mode = int(ram[b + 6] & 7);
        const bool on = mode != 0;
        static int mode_seen[4] = {-1, -1, -1, -1};
        if (mode != mode_seen[p]) {
            printf("NETPEER %.3f ms: port %d mode %d\n", now / 1e6, p, mode);
            mode_seen[p] = mode;
            if (mode != want_mode[p]) err("port mode");
        }
        const uint32_t rr0 = lo(b + 3);
        if (!rd0_set[p]) { rd0_set[p] = true; rx_rd0[p] = rr0; }
        n_deliv[p] = rr0 - rx_rd0[p];
        const uint64_t g = ram[b + 8] & 0x1FFFFFFFFull;
        if (g != geom[p]) {
            geom[p] = g;
            char gs[16];
            if (g >> 32) snprintf(gs, sizeof gs, "none");
            else snprintf(gs, sizeof gs, "%ux%u", unsigned(g & 0xffff), unsigned(g >> 16 & 0xffff));
            printf("NETPEER %.3f ms: port %d geometry %s\n", now / 1e6, p, gs);
            if (g) geom_seen[p] += (geom_seen[p].empty() ? "" : ",") + std::string(gs);
        }
        const int d = int(ram[b + 4] & 1);
        if (d != dtr[p]) {
            if (dtr[p] >= 0) n_dtr[p]++;
            printf("NETPEER %.3f ms: port %d DTR %d\n", now / 1e6, p, d);
            dtr[p] = d;
            // The self-test switches sizes before any host can connect, so
            // the check starts from the size in effect when DTR rises.
            if (d && geom[p]) {
                char gs[16];
                if (geom[p] >> 32) snprintf(gs, sizeof gs, "none");
                else snprintf(gs, sizeof gs, "%ux%u", unsigned(geom[p] & 0xffff), unsigned(geom[p] >> 16 & 0xffff));
                geom_seen[p] = gs;
            }
        }
        if (ext) {
            const uint32_t hr = lo(b + 1), hw = lo(b + 2);
            if (hr != tx_rd[p]) {
                if (hr - tx_rd[p] > S) err("vt-netd TX read over S");
                else
                    for (uint32_t c = tx_rd[p]; c != hr; c++) {
                        printf("NETPEER %.3f ms: port %d TX %02X\n", now / 1e6, p, bytes()[ring(p, false, c)]);
#ifdef NETD
                        if (netd && p == 0) nd_line(0, bytes()[ring(p, false, c)], now / 1000);
#endif
                    }
                n_echo[p] += hr - tx_rd[p];
                tx_rd[p] = hr;
            }
            if (hw != rx_wr[p]) {
                if (hw - lo(b + 3) > S) err("vt-netd RX distance over S");
                for (uint32_t c = rx_wr[p]; c != hw; c++) {
                    printf("NETPEER %.3f ms: port %d RX %02X\n", now / 1e6, p, bytes()[ring(p, true, c)]);
#ifdef NETD
                    if (netd && p == 0) nd_line(1, bytes()[ring(p, true, c)], now / 1000);
#endif
                }
                n_rx[p] += hw - rx_wr[p];
                rx_wr[p] = hw;
            }
            continue;
        }
        uint64_t m = ram[b + 5] & 0xff00;
        if (on) m |= 0xD;   // DCD, CTS, DSR
        if (on && p == 0 && !brk_sent && now >= brk_at_ns) {
            brk_sent = true;
            m = (m & ~0xff00ull) | ((m + 0x100) & 0xff00);
            printf("NETPEER %.3f ms: port 0 break\n", now / 1e6);
        }
        ram[b + 5] = m;
        ram[b + 10] = on ? 3 : 0;   // online
        if (!on) continue;
        const uint32_t tw = lo(b), rr = lo(b + 3);
        if (tw - tx_rd[p] > S) { err("TX distance over S"); tx_rd[p] = tw; }
        if (rx_wr[p] - rr > S) err("RX distance over S");
        while (tx_rd[p] != tw && rx_wr[p] - rr < S) {
            const uint8_t c = bytes()[ring(p, false, tx_rd[p])];
            printf("NETPEER %.3f ms: port %d TX %02X\n", now / 1e6, p, c);
            tx_rd[p]++;
            n_echo[p]++;
            put_rx(p, c);
        }
        if (p == 0 && !rx_sent && !rx_text.empty() && now >= rx_at_ns) {
            rx_sent = true;
            for (char c : rx_text) put_rx(0, uint8_t(c));
            printf("NETPEER %.3f ms: port 0 host sends \"%s\"\n", now / 1e6, rx_text.c_str());
        }
        if (p == 1 && !rx1_sent && !rx1_text.empty() && now >= rx1_at_ns) {
            rx1_sent = true;
            for (char c : rx1_text) put_rx(1, uint8_t(c));
            printf("NETPEER %.3f ms: port 1 host sends \"%s\"\n", now / 1e6, rx1_text.c_str());
        }
        ram[b + 1] = tx_rd[p];
        ram[b + 2] = rx_wr[p];
    }
}

extern "C" int vp_errors() { return n_errors; }

extern "C" void vp_final() {
#ifdef NETD
    if (netd) nd_final();
#endif
    if (!geom_want.empty() && geom_seen[0] != geom_want) err("port 0 geometry sequence");
    if (!geom_want1.empty()) {
        const std::string& s1 = geom_seen[1];
        const size_t c = s1.rfind(',');
        if ((c == std::string::npos ? s1 : s1.substr(c + 1)) != geom_want1) err("port 1 geometry");
    }
    printf("NETPEER geometry port 0: %s, port 1: %s\n", geom_seen[0].c_str(), geom_seen[1].c_str());
    if (ext && uint32_t(ram[8]) == beat0) err("vt-netd heartbeat never moved");
    printf("NETPEER epochs %d, longest word-0 gap %.3f ms, port 0: %llu echoed, %llu to the terminal, "
           "%llu on its line, %d DTR changes; port 1: %llu echoed, %d DTR changes; header %s; errors %d\n",
           n_epochs, max_gap_ns / 1e6, (unsigned long long)n_echo[0], (unsigned long long)n_rx[0],
           (unsigned long long)n_deliv[0], n_dtr[0], (unsigned long long)n_echo[1], n_dtr[1],
           named ? "seen" : "never seen", n_errors);
}

// +keyfile=<path>: keys "<row> <col> <down ms> <up ms>", read as lines are
// added (e.g. between snapshot windows); 1 when *r.. hold the next one.
extern "C" int kf_next(const char* path, int* r, int* c, long long* d, long long* u) {
    static long off;
    static std::string part;
    FILE* f = fopen(path, "r");
    if (!f) return 0;
    fseek(f, off, SEEK_SET);
    int ch, got = 0;
    while (!got && (ch = fgetc(f)) != EOF) {
        off++;
        if (ch != '\n') { part += char(ch); continue; }
        got = !part.empty() && part[0] != '#' && sscanf(part.c_str(), "%d %d %lld %lld", r, c, d, u) == 4;
        part.clear();
    }
    fclose(f);
    return got;
}
