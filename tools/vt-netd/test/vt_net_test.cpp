// Host bench for vt_net: a window in ordinary memory, a fake core, the
// peers from servers.py and local TCP clients and pty users.
// Usage: vt_net_test DIR TELNET_PORT TLS_PORT PORT_BASE
// DIR holds cert.pem (the peer's) and other.pem (an unrelated CA).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <termios.h>
#include <sys/ioctl.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <signal.h>
#include <dirent.h>
#include <string>
#include <map>

#include "../vt_net.h"

static uint64_t mem[VTN_WORDS];
static volatile uint64_t *w = mem;
static std::string out[VTN_MAXPORTS];
static size_t cur[VTN_MAXPORTS];
static uint32_t tx_wr[VTN_MAXPORTS], rx_rd[VTN_MAXPORTS];
static int N = 0;
static uint32_t S = 4096;
static bool paused;
static int fails, checks, base;
static uint64_t worst_us;
static std::string ptydir;

static uint64_t now_us(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
}

#define PW(p, o) w[VTN_W_PORT(p) + (o)]

static uint64_t str8(const char *s)
{
	uint64_t v = 0;
	memcpy(&v, s, strnlen(s, 8));
	return v;
}

// The core's start sequence (serial-bridge note §5).
static void core_start(int epoch, int n, int scode, int mode)
{
	N = n;
	S = VTN_RING_SIZE(scode);
	for (int p = 0; p < VTN_MAXPORTS; p++)
	{
		PW(p, VTN_P_TXWR) = PW(p, VTN_P_RXRD) = 0;
		tx_wr[p] = rx_rd[p] = 0;
		out[p].clear();
		cur[p] = 0;
		PW(p, VTN_P_CTLO) = VTN_CO_DTR | VTN_CO_RTS;
		PW(p, VTN_P_MODE) = mode;
		PW(p, VTN_P_LINE) = 9600 | (8ULL << 32) | (1ULL << 38);
		PW(p, VTN_P_GEOM) = 0;
		char l[16];
		snprintf(l, sizeof l, "tty%d", p);
		PW(p, VTN_P_LABEL) = str8(l);
	}
	w[VTN_W_MODEL] = str8("VT520");
	w[VTN_W_LAYOUT] = VTN_LAYOUT | (scode << 8);
	w[VTN_W_MAGIC] = VTN_MAGIC;
	w[VTN_W_CORE] = (uint64_t)epoch | ((uint64_t)n << 8) | ((uint64_t)str8("TEST") << 32);
}

static bool present(void)
{
	uint64_t a = w[VTN_W_ANSWER];
	return (uint32_t)(a >> 32) == VTN_ID && (uint8_t)a == (uint8_t)w[VTN_W_CORE];
}

// A slow terminal on one port: the line takes `line` bytes per pass from
// the RX ring into a buffer of `cap`, the terminal empties `proc` per pass,
// and sends XOFF at `hi`, XON at `lo` (as the VT520 RM's thresholds).
static struct
{
	int port = -1, line, proc, cap, hi, lo, bufn;
	bool xoff;
	uint64_t rx, xoff_at, max_after, lost, xoffs;
} T;

// one byte straight into the TX ring (the ring is never full here)
static void tx_byte(int p, uint8_t c)
{
	((volatile uint8_t *)w + VTN_TX_OFF(p, S))[tx_wr[p]++ & (S - 1)] = c;
	PW(p, VTN_P_TXWR) = tx_wr[p];
}

static void term_line(int p)
{
	uint32_t wr = (uint32_t)PW(p, VTN_P_RXWR);
	const volatile uint8_t *r = (const volatile uint8_t *)w + VTN_RX_OFF(p, S);
	for (int k = 0; k < T.line && rx_rd[p] != wr; k++)
	{
		out[p] += (char)r[rx_rd[p]++ & (S - 1)];
		T.rx++;
		if (T.bufn < T.cap) T.bufn++;
		else T.lost++;
	}
	PW(p, VTN_P_RXRD) = rx_rd[p];
	T.bufn -= T.bufn < T.proc ? T.bufn : T.proc;
	if (!T.xoff && T.bufn >= T.hi)
	{
		tx_byte(p, 0x13);
		T.xoff = true;
		T.xoff_at = T.rx;
		T.xoffs++;
	}
	else if (T.xoff)
	{
		if (T.rx - T.xoff_at > T.max_after) T.max_after = T.rx - T.xoff_at;
		if (T.bufn <= T.lo) { tx_byte(p, 0x11); T.xoff = false; }
	}
}

static void step(void)
{
	uint64_t t0 = now_us();
	vt_net_service(w, t0 / 1000);
	uint64_t d = now_us() - t0;
	if (d > worst_us) worst_us = d;
	// the core uses the rings only while vt-netd answers its epoch
	if (present() && !paused)
		for (int p = 0; p < N; p++)
		{
			if (p == T.port) { term_line(p); continue; }
			uint32_t wr = (uint32_t)PW(p, VTN_P_RXWR);
			const volatile uint8_t *r = (const volatile uint8_t *)w + VTN_RX_OFF(p, S);
			while (rx_rd[p] != wr) out[p] += (char)r[rx_rd[p]++ & (S - 1)];
			PW(p, VTN_P_RXRD) = rx_rd[p];
		}
	usleep(1000);
}

static void run_ms(int ms)
{
	uint64_t end = now_us() + ms * 1000ULL;
	while (now_us() < end) step();
}

// Core TX; waits while the ring is full, as the core would.
static void send(int p, const std::string &s)
{
	volatile uint8_t *r = (volatile uint8_t *)w + VTN_TX_OFF(p, S);
	for (unsigned char c : s)
	{
		while (tx_wr[p] - (uint32_t)PW(p, VTN_P_TXRD) >= S) { PW(p, VTN_P_TXWR) = tx_wr[p]; step(); }
		r[tx_wr[p]++ & (S - 1)] = c;
	}
	PW(p, VTN_P_TXWR) = tx_wr[p];
	step();
}

static bool expect(int p, const std::string &needle, int ms, const char *what)
{
	uint64_t end = now_us() + ms * 1000ULL;
	checks++;
	for (;;)
	{
		size_t f = out[p].find(needle, cur[p]);
		if (f != std::string::npos)
		{
			cur[p] = f + needle.size();
			printf("ok   %s\n", what);
			return true;
		}
		if (now_us() > end) break;
		step();
	}
	std::string tail = out[p].substr(cur[p]);
	if (tail.size() > 200) tail = tail.substr(tail.size() - 200);
	for (auto &c : tail) if ((unsigned char)c < ' ' || (unsigned char)c > '~') c = '.';
	printf("FAIL %s: no \"%s\" in \"%s\"\n", what, needle.c_str(), tail.c_str());
	fails++;
	cur[p] = out[p].size();
	return false;
}

static void check(bool c, const char *what)
{
	checks++;
	if (!c) fails++;
	printf("%s %s\n", c ? "ok  " : "FAIL", what);
}

static void at(int p, const std::string &cmd, const std::string &resp, int ms, const char *what)
{
	send(p, cmd + "\r");
	expect(p, resp, ms, what);
}

static int state(int p) { return (int)(PW(p, VTN_P_STATE) & 0xFF); }
static int ctli(int p) { return (int)(PW(p, VTN_P_CTLI) & 0xFF); }
static int dcd(int p) { return ctli(p) & VTN_CI_DCD; }
static void set_dtr(int p, int on)
{
	PW(p, VTN_P_CTLO) = (PW(p, VTN_P_CTLO) & ~(uint64_t)VTN_CO_DTR) | (on ? VTN_CO_DTR : 0);
	run_ms(5);
}

// ---- TCP clients ----

static std::map<int, std::string> rcvd;

static int cli(int port)
{
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in a;
	memset(&a, 0, sizeof a);
	a.sin_family = AF_INET;
	a.sin_port = htons(port);
	a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (connect(fd, (struct sockaddr *)&a, sizeof a)) { close(fd); return -1; }
	fcntl(fd, F_SETFL, O_NONBLOCK);
	rcvd[fd].clear();
	return fd;
}

// Pumps the service; returns 0 at EOF, 1 otherwise.
static int cli_pump(int fd)
{
	char b[4096];
	for (;;)
	{
		ssize_t n = recv(fd, b, sizeof b, 0);
		if (n > 0) { rcvd[fd].append(b, n); continue; }
		if (n == 0) return 0;
		return 1;
	}
}

static bool cli_expect(int fd, const std::string &needle, int ms, const char *what)
{
	uint64_t end = now_us() + ms * 1000ULL;
	checks++;
	for (;;)
	{
		cli_pump(fd);
		size_t f = rcvd[fd].find(needle);
		if (f != std::string::npos)
		{
			rcvd[fd].erase(0, f + needle.size());
			printf("ok   %s\n", what);
			return true;
		}
		if (now_us() > end) break;
		step();
	}
	std::string tail = rcvd[fd];
	for (auto &c : tail) if ((unsigned char)c < ' ' || (unsigned char)c > '~') c = '.';
	printf("FAIL %s: no match in \"%s\"\n", what, tail.substr(0, 200).c_str());
	fails++;
	return false;
}

static bool cli_closed(int fd, int ms)
{
	uint64_t end = now_us() + ms * 1000ULL;
	while (now_us() < end)
	{
		if (!cli_pump(fd)) return true;
		step();
	}
	return false;
}

static void cli_send(int fd, const std::string &s)
{
	size_t o = 0;
	while (o < s.size())
	{
		ssize_t n = ::send(fd, s.data() + o, s.size() - o, MSG_NOSIGNAL);
		if (n > 0) o += n;
		else { cli_pump(fd); step(); }
	}
	step();
}

static bool wait_for(bool (*cond)(int), int arg, int ms)
{
	uint64_t end = now_us() + ms * 1000ULL;
	while (now_us() < end) { if (cond(arg)) return true; step(); }
	return cond(arg);
}

static bool is_dcd(int p) { return dcd(p); }
static bool no_dcd(int p) { return !dcd(p); }

static std::string pattern(int n, int seed)
{
	std::string s;
	for (int i = 0; i < n; i++) s += (char)((i * 7 + seed + i / 251) & 0xFF);
	return s;
}

static const std::string IACs(const char *b, int n) { return std::string(b, n); }

// ---- XON/XOFF ----

static void term_on(int p, int hi, int lo)
{
	T = {};
	T.port = p;
	T.line = 60;
	T.proc = 20;
	T.cap = 1024;
	T.hi = hi;
	T.lo = lo;
	out[p].clear();
	cur[p] = 0;
}

// Floods `data` from fd (the host side) into a slow terminal on port p;
// true when all of it arrived.
static bool flood(int p, int fd, const std::string &data, int ms)
{
	size_t o = 0;
	uint64_t end = now_us() + ms * 1000ULL;
	while (out[p].size() < data.size() && now_us() < end)
	{
		if (o < data.size())
		{
			ssize_t n = write(fd, data.data() + o, data.size() - o);
			if (n > 0) o += n;
		}
		step();
	}
	return out[p] == data;
}

static void flood_checks(int p, const std::string &data, bool ok, const char *mode)
{
	char what[160];
	snprintf(what, sizeof what, "%s: %zu bytes into a slow terminal intact, none over its buffer", mode, data.size());
	check(ok && !T.lost, what);
	snprintf(what, sizeof what, "%s: %llu XOFFs; at most %llu bytes after XOFF", mode,
		(unsigned long long)T.xoffs, (unsigned long long)T.max_after);
	check(T.xoffs > 0 && T.max_after <= 128, what);
	run_ms(20);
	check(!T.xoff && (uint32_t)PW(p, VTN_P_RXWR) == rx_rd[p], "terminal back at XON, nothing left behind");
}

static int lst(int port)
{
	int fd = socket(AF_INET, SOCK_STREAM, 0), one = 1;
	setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
	struct sockaddr_in a;
	memset(&a, 0, sizeof a);
	a.sin_family = AF_INET;
	a.sin_port = htons(port);
	a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(fd, (struct sockaddr *)&a, sizeof a) || listen(fd, 1)) { close(fd); return -1; }
	return fd;
}

static int acc(int l, int ms)
{
	uint64_t end = now_us() + ms * 1000ULL;
	while (now_us() < end)
	{
		struct pollfd pf = { l, POLLIN, 0 };
		if (poll(&pf, 1, 0) > 0)
		{
			int fd = accept(l, NULL, NULL);
			fcntl(fd, F_SETFL, O_NONBLOCK);
			return fd;
		}
		step();
	}
	return -1;
}

// A writer on the slave against a core that takes RX slowly: one write
// of `chunk` per pass, faster than the core; how far it runs ahead of
// what the core has taken once it has been going for a while.
static size_t lead_run(int s, int line, int chunk, int ms, size_t *wrote)
{
	term_on(0, 1 << 30, 0);
	T.line = line;
	T.proc = line;
	T.cap = 1 << 30;
	std::string d = pattern(chunk, 3);
	size_t o = 0, lead = 0;
	uint64_t t0 = now_us();
	while (now_us() - t0 < ms * 1000ULL)
	{
		ssize_t n = write(s, d.data(), d.size());
		if (n > 0) o += n;
		step();
		if (now_us() - t0 > ms * 500ULL && o - out[0].size() > lead) lead = o - out[0].size();
	}
	*wrote = o;
	return lead;
}

static void lead_tests(const std::string &link)
{
	int s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	struct termios t;
	tcgetattr(s, &t);
	t.c_iflag |= IXON;
	tcsetattr(s, TCSANOW, &t);
	run_ms(20);
	char what[160];

	// 1 byte a pass, about 1000 bytes/s: the RX window settles at 16
	size_t wrote, lead = lead_run(s, 1, 16, 1500, &wrote);
	snprintf(what, sizeof what, "IXON, slow core: writer at most %zu bytes ahead (%zu written)", lead, wrote);
	check(lead <= 256 && wrote > 1000, what);

	// a fast core is not slowed: 64 KB in 2 KB writes
	T.port = -1;
	run_ms(200);
	term_on(0, 1 << 30, 0);
	T.port = -1;
	std::string d = pattern(2048, 9);
	size_t o = 0;
	uint64_t t0 = now_us();
	while (out[0].size() < 65536 && now_us() - t0 < 5000000)
	{
		if (o < 65536)
		{
			ssize_t n = write(s, d.data(), 65536 - o < d.size() ? 65536 - o : d.size());
			if (n > 0) o += n;
		}
		step();
	}
	snprintf(what, sizeof what, "IXON, fast core: 64 KB in %llu ms", (unsigned long long)((now_us() - t0) / 1000));
	check(out[0].size() == 65536 && now_us() - t0 < 3000000, what);

	// IXON off: as before, the queue and pty fill ahead of the core
	t.c_iflag &= ~IXON;
	tcsetattr(s, TCSANOW, &t);
	run_ms(20);
	lead = lead_run(s, 1, 16, 600, &wrote);
	snprintf(what, sizeof what, "-ixon, slow core: writer %zu bytes ahead, unchanged", lead);
	check(lead > 4096, what);
	T.port = -1;
	close(s);
	run_ms(50);
}

static void flow_tests(void)
{
	core_start(10, 2, 2, VTN_M_RAW);
	PW(1, VTN_P_MODE) = VTN_M_DIAL;
	run_ms(20);
	std::string link = ptydir + "/tty0";
	int s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	check(s >= 0 && wait_for(is_dcd, 0, 500), "flow: raw slave open");
	struct termios t;
	check(!tcgetattr(s, &t) && (t.c_iflag & IXON) && !(t.c_iflag & IXANY), "new pty: raw with IXON");
	char b[256];

	// raw, IXON: XOFF at 768 of 1024 leaves 256 for the bytes in flight
	std::string data = pattern(40000, 5);
	term_on(0, 768, 128);
	flood_checks(0, data, flood(0, s, data, 20000), "raw IXON");
	check(read(s, b, sizeof b) < 0, "raw IXON: DC1/DC3 taken, not passed to the pty");

	// A terminal at 9600 baud (a byte a pass) that stops reading: XOFF at
	// 64, then XON while still that full (the VT420's redisplay at 0:1A8D
	// can); its next XOFF at 219 leaves 35 bytes of its 254.
	data = pattern(300, 7);
	term_on(0, 64, 0);
	T.line = 1; T.proc = 0; T.cap = 254;
	if (write(s, data.data(), data.size()) != (ssize_t)data.size()) {}
	run_ms(200);
	tx_byte(0, 0x11);
	T.xoff = false; T.hi = 219;
	run_ms(400);
	check(T.xoffs == 2 && !T.lost, "XON while 64 full, XOFF again at 219: nothing over 254");
	T.port = -1;
	tx_byte(0, 0x11);
	run_ms(100);

	// Hold: XOFF stops output and the slave's writer until XON (the
	// bytes written just before are taken with the XOFF, not sent)
	T.port = -1;
	out[0].clear(); cur[0] = 0;
	if (write(s, "held", 4) != 4) {}
	send(0, "\x13");
	run_ms(50);
	check(out[0].empty(), "XOFF: nothing reaches the core");
	check(write(s, "more", 4) < 0 && errno == EAGAIN, "XOFF: the slave's writer blocks");
	send(0, "\x11");
	expect(0, "held", 500, "XON: output resumes");
	run_ms(20);
	check(write(s, "more", 4) == 4, "XON: the slave's writer runs again");
	expect(0, "more", 500, "XON: its bytes arrive");

	// VSTOP/VSTART and IXANY follow the slave's termios
	t.c_cc[VSTOP] = 'S'; t.c_cc[VSTART] = 'Q'; t.c_iflag |= IXANY;
	tcsetattr(s, TCSANOW, &t);
	run_ms(5);
	if (write(s, "anyx", 4) != 4) {}
	send(0, "S");
	run_ms(30);
	check(out[0].find("anyx") == std::string::npos, "VSTOP from termios stops output");
	check(write(s, "z", 1) < 0 && errno == EAGAIN, "VSTOP from termios stops the slave");
	send(0, "k");
	expect(0, "anyx", 500, "IXANY: any byte restarts output");
	usleep(20000);
	check(read(s, b, sizeof b) == 1 && b[0] == 'k', "IXANY: the restarting byte is data");
	run_ms(10);
	check(write(s, "z", 1) == 1, "IXANY: the slave runs again");
	expect(0, "z", 500, "IXANY: its byte arrives");
	t.c_cc[VSTOP] = 0x13; t.c_cc[VSTART] = 0x11; t.c_iflag &= ~IXANY;
	tcsetattr(s, TCSANOW, &t);

	// XON in the TX ring behind a pty input nobody reads still restarts
	// output: type until vt-netd stops taking bytes, then XON
	send(0, "\x13");
	{
		volatile uint8_t *r = (volatile uint8_t *)w + VTN_TX_OFF(0, S);
		int still = 0;
		for (int k = 0; k < 400000 && still < 100; k++)
		{
			uint32_t d = tx_wr[0] - (uint32_t)PW(0, VTN_P_TXRD);
			if (d < S - 1) { r[tx_wr[0]++ & (S - 1)] = 'x'; PW(0, VTN_P_TXWR) = tx_wr[0]; still = 0; continue; }
			step();
			still++;
		}
		check(still >= 100, "pty input full: vt-netd stops taking TX");
		tx_byte(0, 0x11);
		run_ms(20);
		check(write(s, "late", 4) == 4, "XON behind a full pty input restarts the slave");
		expect(0, "late", 1000, "XON queued behind a full pty input restarts output");
		for (int k = 0; k < 2000 && tx_wr[0] != (uint32_t)PW(0, VTN_P_TXRD); k++)
		{
			while (read(s, b, sizeof b) > 0) {}
			step();
		}
		while (read(s, b, sizeof b) > 0) {}
		check(tx_wr[0] == (uint32_t)PW(0, VTN_P_TXRD), "typed bytes drain once read");
	}

	// IXON off: DC3 is data, and clearing IXON while stopped restarts
	if (write(s, "stuck?", 6) != 6) {}
	send(0, "\x13");
	run_ms(20);
	check(write(s, "!", 1) < 0 && errno == EAGAIN, "XOFF before clearing IXON: the slave is stopped");
	t.c_iflag &= ~IXON;
	tcsetattr(s, TCSANOW, &t);
	expect(0, "stuck?", 500, "clearing IXON while stopped restarts output");
	run_ms(10);
	check(write(s, "!", 1) == 1, "clearing IXON restarts the slave");
	send(0, "\x13");
	if (write(s, "free", 4) != 4) {}
	expect(0, "free", 500, "-ixon: DC3 does not stop output");
	{
		uint64_t end = now_us() + 500000;
		ssize_t n = -1;
		while (n <= 0 && now_us() < end) { n = read(s, b, sizeof b); if (n <= 0) step(); }
		check(n == 1 && b[0] == 0x13, "-ixon: DC3 reaches the pty as data");
	}
	close(s);

	// The writer closes the pty: what it wrote still arrives, and still
	// under XON/XOFF
	s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	tcgetattr(s, &t);
	t.c_iflag |= IXON;
	tcsetattr(s, TCSANOW, &t);
	run_ms(20);
	if (write(s, "after-close", 11) != 11) {}
	send(0, "\x13");
	run_ms(20);
	close(s);
	run_ms(50);
	check(out[0].find("after-close", cur[0]) == std::string::npos, "writer closed under XOFF: output still stopped");
	send(0, "\x11");
	expect(0, "after-close", 500, "XON: the closed writer's output resumes");
	s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	if (write(s, "quick", 5) != 5) {}
	close(s);
	expect(0, "quick", 500, "write and close at once: the bytes arrive");

	// A slave closed while stopped is restarted for the next writer.
	s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	tcgetattr(s, &t);
	t.c_iflag |= IXON;
	tcsetattr(s, TCSANOW, &t);
	run_ms(20);
	send(0, "\x13");
	run_ms(20);
	check(write(s, "x", 1) < 0 && errno == EAGAIN, "XOFF stops the slave");
	close(s);
	run_ms(20);
	s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	check(write(s, "reopen", 6) == 6, "reopened under XOFF: the slave is not left stopped");
	send(0, "\x11");
	expect(0, "reopen", 500, "XON: the new writer's bytes arrive");
	close(s);
	run_ms(20);

	lead_tests(link);

	// dial-out, &K4 (default): the same flood from a raw TCP host
	int l = lst(base + 20);
	char dl[64];
	snprintf(dl, sizeof dl, "ATDT 127.0.0.1:%d,raw", base + 20);
	at(1, dl, "CONNECT", 3000, "flow: dial a raw TCP host");
	int h = acc(l, 1000);
	check(h >= 0, "flow: host accepted");
	data = pattern(40000, 6);
	term_on(1, 768, 128);
	flood_checks(1, data, flood(1, h, data, 20000), "dial-out &K4");
	check(cli_pump(h) && rcvd[h].empty(), "dial-out &K4: DC1/DC3 not sent to the host");
	T.port = -1;
	run_ms(300);
	send(1, "+++");
	run_ms(1100);
	at(1, "AT&K0O", "CONNECT", 1000, "AT&K0, back online");
	send(1, "\x13");
	cli_send(h, "go");
	expect(1, "go", 500, "&K0: DC3 does not stop output");
	cli_expect(h, "\x13", 500, "&K0: DC3 reaches the host");
	close(h);
	close(l);
	T.port = -1;
}

// ---- ATD ssh: with a stand-in ssh client ----

static const char fake_ssh[] =
	"#!/bin/sh\n"
	"for a; do d=$a; done\n"
	"case \"$d\" in\n"
	"hupper@*) trap '' HUP; echo \"TERM:$TERM PID:$$\"; while :; do sleep 0.1; done;;\n"
	"flood@*) seq 1 8000; read x; exit 0;;\n"
	"esac\n"
	"echo \"ARGV:$*|\"\n"
	"echo \"TERM:$TERM\"\n"
	"echo \"SIZE:$(stty size)\"\n"
	"echo \"PID:$$\"\n"
	"echo \"LEAKS:$(ls -l /proc/$$/fd | grep -c 'socket:\\|ptmx')\"\n"
	"read x\n"
	"echo \"GOT:$x\"\n"
	"echo \"SIZE2:$(stty size)\"\n"
	"read x\n";

static int nfds(void)
{
	int n = 0;
	DIR *d = opendir("/proc/self/fd");
	if (!d) return -1;
	while (readdir(d)) n++;
	closedir(d);
	return n;
}

// pid printed as PID:n on port p
static pid_t got_pid(int p)
{
	size_t f = out[p].rfind("PID:");
	return f == std::string::npos ? 0 : (pid_t)atoi(out[p].c_str() + f + 4);
}

static bool reaped(int pid) { return kill(pid, 0) < 0 && errno == ESRCH; }

static void ssh_tests(const std::string &dir)
{
	std::string fake = dir + "/fake-ssh";
	FILE *fp = fopen(fake.c_str(), "w");
	fputs(fake_ssh, fp);
	fclose(fp);
	chmod(fake.c_str(), 0755);
	// a socket the child must not inherit
	int leak = socket(AF_INET, SOCK_STREAM, 0);
	core_start(11, 2, 2, VTN_M_DIAL);
	PW(0, VTN_P_GEOM) = 100 | (36 << 16);
	run_ms(20);
	int fds0 = nfds();

	vt_net_ssh((dir + "/none").c_str());
	at(0, "ATD ssh:host", "NO CARRIER", 1000, "ssh: missing client, NO CARRIER");
	at(0, "ATI3", "no ssh client", 500, "ssh: ATI3 says why");
	vt_net_ssh(fake.c_str());

	static const char *bad[] = { "ssh:-oProxyCommand=x", "ssh:-l@h", "ssh:u@-h", "ssh:h;id", "ssh:a b", "ssh:$(id)",
		"ssh:h:0", "ssh:h:x", "ssh:", "ssh:u@", "ssh:@h", "ssh:a@b@c", "ssh:[::1", "ssh:h,raw" };
	for (const char *b : bad)
	{
		char what[80];
		snprintf(what, sizeof what, "ssh: %s refused", b);
		at(0, std::string("ATD ") + b, "ERROR", 500, what);
	}
	at(0, "ATDS ssh:h", "ERROR", 500, "ssh: ATDS ssh: refused");
	at(0, "ATDSSH:h:0", "ERROR", 500, "ssh: ATDSSH: is ssh, not TLS");
	check(vt_net_ssu_service("x=ssh:-h") && vt_net_ssu_service("x=ssh:u@h;x") && !vt_net_ssu_service("sshs=ssh:me@h:22"),
		"ssh services: malformed refused, good one taken");

	at(0, "ATD ssh:kevin@example.org:2222", "CONNECT", 2000, "ssh: CONNECT");
	expect(0, "ARGV:-p 2222 -- kevin@example.org|", 2000, "ssh: argv with port and --");
	expect(0, "TERM:vt220", 500, "ssh: TERM vt220 by default");
	expect(0, "SIZE:36 100", 500, "ssh: pty window size from the session");
	expect(0, "LEAKS:0", 500, "ssh: no vt-netd fds in the child");
	check(dcd(0) && state(0) == VTN_ST_ONLINE, "ssh: online, DCD");
	PW(0, VTN_P_GEOM) = 132 | (48 << 16);
	run_ms(30);
	send(0, "hello\r");
	expect(0, "GOT:hello", 1000, "ssh: typing reaches ssh");
	expect(0, "SIZE2:48 132", 1000, "ssh: size change follows");
	pid_t pid = got_pid(0);
	send(0, "bye\r");
	expect(0, "NO CARRIER", 3000, "ssh: exit, NO CARRIER");
	check(!dcd(0) && state(0) == VTN_ST_COMMAND, "ssh: back in command mode, DCD low");
	check(pid > 0 && wait_for(reaped, pid, 1000), "ssh: exited child reaped");

	at(0, "ATS12=5", "OK", 500, "ssh: short guard time");
	check(vt_net_ssh_term("") && vt_net_ssh_term("vt 220") && vt_net_ssh_term("x;y") && !vt_net_ssh_term("model"),
		"ssh: --ssh-term names checked");
	at(0, "ATDT ssh:[::1]", "CONNECT", 2000, "ssh: CONNECT, IPv6");
	expect(0, "ARGV:-- ::1|", 2000, "ssh: no port, no -p");
	expect(0, "TERM:vt520", 500, "ssh: --ssh-term model sends the model's name");
	expect(0, "LEAKS:", 500, "ssh: running");
	pid = got_pid(0);
	run_ms(150);
	send(0, "+++");
	run_ms(150);
	expect(0, "OK", 500, "ssh: +++ command mode");
	at(0, "ATH", "OK", 500, "ssh: ATH");
	check(!dcd(0) && pid > 0 && wait_for(reaped, pid, 1000), "ssh: ATH kills and reaps ssh");

	vt_net_ssh_term("xterm+x.1_a-b");
	at(0, "ATD ssh:hupper@h", "CONNECT", 2000, "ssh: CONNECT, child ignores SIGHUP");
	expect(0, "TERM:xterm+x.1_a-b PID:", 2000, "ssh: --ssh-term NAME sent as is");
	run_ms(20);
	pid = got_pid(0);
	set_dtr(0, 0);
	expect(0, "NO CARRIER", 500, "ssh: DTR drop hangs up");
	run_ms(500);
	check(pid > 0 && !reaped(pid), "ssh: SIGHUP ignored, still there");
	check(wait_for(reaped, pid, 3000), "ssh: SIGKILL after SIGHUP, reaped");
	set_dtr(0, 1);

	// XON/XOFF and the RX window as on other lines
	std::string data;
	for (int k = 1; k <= 8000; k++) data += std::to_string(k) + "\r\n";
	term_on(0, 768, 128);
	send(0, "ATD ssh:flood@h\r");
	uint64_t end = now_us() + 20000000;
	while (out[0].find(data) == std::string::npos && now_us() < end) step();
	check(out[0].find(data) != std::string::npos && !T.lost, "ssh: 38893 bytes into a slow terminal intact");
	char what[120];
	snprintf(what, sizeof what, "ssh: %llu XOFFs; at most %llu bytes after XOFF (window 128)",
		(unsigned long long)T.xoffs, (unsigned long long)T.max_after);
	check(T.xoffs > 0 && T.max_after <= 128, what);
	send(0, "x\r");
	expect(0, "NO CARRIER", 3000, "ssh: flood ends");
	T.port = -1;

	run_ms(50);
	check(nfds() == fds0, "ssh: no fd leak");
	close(leak);
}

int main(int argc, char **argv)
{
	if (argc < 5) { fprintf(stderr, "usage: %s DIR TELNET_PORT TLS_PORT PORT_BASE\n", argv[0]); return 2; }
	std::string dir = argv[1], tp = argv[2], sp = argv[3];
	base = atoi(argv[4]);
	std::string ca = dir + "/cert.pem", other = dir + "/other.pem", none = dir + "/none.pem", lo = "127.0.0.1:" + tp, ls = "localhost:" + sp;
	ptydir = dir + "/pty";
	vt_net_ca_file(ca.c_str());
	vt_net_config("127.0.0.1", base, ptydir.c_str());

	// fd 0 belongs to the host program; the first ring-up must not close it
	int nul = open("/dev/null", O_RDONLY);
	if (nul > 0) { dup2(nul, 0); close(nul); }
	ino_t ino0 = 0;
	{ struct stat st; if (!fstat(0, &st)) ino0 = st.st_ino; }

	// --- session service specs ---
	check(!vt_net_ssu_service("mail=pty") && !vt_net_ssu_service("*=modem") && !vt_net_ssu_service("sh=exec:/bin/login") &&
		!vt_net_ssu_service("bbs=tls:bbs.example:992") && !vt_net_ssu_service("e=127.0.0.1:7,raw"),
		"session services: pty, modem, exec, dial");
	check(vt_net_ssu_service("x") && vt_net_ssu_service("=pty") && vt_net_ssu_service("x=") &&
		vt_net_ssu_service("x=exec:") && vt_net_ssu_service("x=host:99999") && vt_net_ssu_service("x=a b"),
		"session services: malformed refused");

	// --- header checks: nothing is served without magic, layout and epoch ---
	core_start(1, 2, 2, VTN_M_DIAL);
	w[VTN_W_MAGIC] = 0x4C5245535254534EULL;
	run_ms(10);
	check(!w[VTN_W_ANSWER], "wrong magic: no answer");
	w[VTN_W_MAGIC] = VTN_MAGIC;
	w[VTN_W_LAYOUT] = 2 | (2 << 8);
	run_ms(10);
	check(!w[VTN_W_ANSWER], "wrong layout: no answer");
	w[VTN_W_LAYOUT] = 1 | (3 << 8);
	run_ms(10);
	check(!w[VTN_W_ANSWER], "ring size code 3: no answer");
	core_start(1, 8, 2, VTN_M_DIAL);
	run_ms(10);
	check(!w[VTN_W_ANSWER], "8 ports of 4 KB do not fit: no answer");
	core_start(0, 2, 2, VTN_M_DIAL);
	run_ms(10);
	check(!w[VTN_W_ANSWER] && !w[VTN_W_BEAT], "epoch 0: no answer, no heartbeat");

	core_start(1, 2, 2, VTN_M_DIAL);
	run_ms(20);
	{
		struct stat st;
		check(!fstat(0, &st) && st.st_ino == ino0, "first ring-up leaves fd 0 open");
	}
	check(w[VTN_W_ANSWER] == (((uint64_t)VTN_ID << 32) | 1), "answer word = {VTND, epoch 1}");
	{
		uint64_t b0 = w[VTN_W_BEAT];
		run_ms(10);
		check(w[VTN_W_BEAT] != b0, "heartbeat moves");
	}
	check((ctli(0) & (VTN_CI_CTS | VTN_CI_DSR)) == (VTN_CI_CTS | VTN_CI_DSR), "dial-out: CTS and DSR high");
	check(!PW(0, VTN_P_LISTEN), "dial-out with S0=0 does not listen");

	// --- AT layer ---
	at(0, "AT", "AT\r\r\nOK\r\n", 500, "AT echoed, OK");
	at(0, "ATE0", "OK", 500, "ATE0");
	send(0, "ATI\r");
	expect(0, "VT-NETD\r\nOK", 500, "ATI without echo");
	at(0, "AT#", "ERROR", 500, "bad command gives ERROR");
	at(0, "ATS12=10", "OK", 500, "guard time 200 ms");
	at(0, "ATS12?", "010", 500, "S12 reads back");
	check(state(0) == VTN_ST_COMMAND && !dcd(0), "command state, DCD low");

	// --- dial, telnet ---
	at(0, "ATDT 127.0.0.1:" + tp, "CONNECT", 3000, "ATDT host:port connects");
	expect(0, "HELLO\r\n", 2000, "greeting");
	check(state(0) == VTN_ST_ONLINE && dcd(0), "online, DCD high");
	check(((PW(0, VTN_P_STATE) >> 33) & 1) && !((PW(0, VTN_P_STATE) >> 32) & 1), "event: telnet, no TLS");
	run_ms(200);
	send(0, "?TTYPE\r");
	expect(0, "TTYPE=VT520\r\n", 2000, "TTYPE answers the core's model");
	send(0, "?NAWS\r");
	expect(0, "NAWS=80,24\r\n", 2000, "NAWS default 80x24");
	PW(0, VTN_P_GEOM) = (48 << 16) | 132;
	run_ms(20);
	send(0, "?NAWS\r");
	expect(0, "NAWS=132,48\r\n", 2000, "NAWS follows geometry change");
	PW(0, VTN_P_GEOM) = 132;
	run_ms(20);
	send(0, "?NAWS\r");
	expect(0, "NAWS=132,24\r\n", 2000, "rows 0 gives 24, columns kept");
	PW(0, VTN_P_GEOM) = VTN_G_NOSCREEN | 132;
	run_ms(20);
	send(0, "?NAWS\r");
	expect(0, "NAWS=off\r\n", 2000, "no screen: NAWS withdrawn (WONT)");
	PW(0, VTN_P_GEOM) = (36 << 16) | 80;
	run_ms(20);
	send(0, "?NAWS\r");
	expect(0, "NAWS=80,36\r\n", 2000, "screen again: NAWS offered and sent");
	PW(0, VTN_P_GEOM) = 132;
	run_ms(20);
	send(0, std::string("A\xff" "B\r"));
	expect(0, "ECHO:41ff42\r\n", 2000, "0xFF to host is sent as IAC IAC");
	send(0, "SENDFF\r");
	expect(0, std::string("FF:\xff\r\n"), 2000, "IAC IAC from host arrives as one 0xFF");
	send(0, "\r");
	expect(0, "ECHO:\r\n", 2000, "CR goes as CR NUL");
	PW(0, VTN_P_CTLO) = VTN_CO_DTR | VTN_CO_RTS | (1 << 8);
	expect(0, "BRK!\r\n", 2000, "break count sends IAC BRK");
	uint8_t b0 = (uint8_t)(PW(0, VTN_P_CTLI) >> 8);
	send(0, "SENDBRK\r");
	run_ms(300);
	check((uint8_t)(PW(0, VTN_P_CTLI) >> 8) == (uint8_t)(b0 + 1), "IAC BRK from host bumps break count");

	// --- +++ and ATH ---
	run_ms(300);
	send(0, "+++");
	run_ms(100);
	check(state(0) == VTN_ST_ONLINE, "still online inside the guard time");
	expect(0, "OK", 1000, "+++ after guard time escapes");
	check(state(0) == VTN_ST_ESCAPED && dcd(0), "escaped, DCD still high");
	at(0, "ATO", "CONNECT", 1000, "ATO returns online");
	send(0, "x+++y\r");
	expect(0, "ECHO:2b2b2b782b2b2b79\r\n", 2000, "+++ goes to the host, also inside data");
	run_ms(300);
	send(0, "+++");
	expect(0, "OK", 1000, "escape again");
	at(0, "ATH", "OK", 1000, "ATH hangs up");
	check(state(0) == VTN_ST_COMMAND && !dcd(0), "command state, DCD low after ATH");

	// --- lookup thread, remote close ---
	at(0, "ATDT localhost:" + tp, "CONNECT", 3000, "host name via lookup thread");
	expect(0, "HELLO\r\n", 2000, "greeting");
	run_ms(200);
	send(0, "?NAWS\r");
	expect(0, "NAWS=132,24\r\n", 2000, "NAWS at connect from the geometry word");
	PW(0, VTN_P_GEOM) = 0;
	send(0, "BYE\r");
	expect(0, "NO CARRIER", 2000, "remote close gives NO CARRIER");
	at(0, "ATDT" + lo, "CONNECT", 3000, "ATDT with no space");
	expect(0, "HELLO", 2000, "greeting");

	// --- DTR drop with &D2 ---
	PW(0, VTN_P_CTLO) = VTN_CO_RTS | (1 << 8);
	expect(0, "NO CARRIER", 1000, "DTR drop hangs up (&D2)");
	check(!dcd(0), "DCD low after DTR drop");
	PW(0, VTN_P_CTLO) = VTN_CO_DTR | VTN_CO_RTS | (1 << 8);
	run_ms(10);

	// --- refused and unknown host ---
	at(0, "ATDT 127.0.0.1:1", "NO CARRIER", 3000, "refused port");
	send(0, "ATI3\r");
	expect(0, "refused", 500, "ATI3 shows the reason");
	at(0, "ATDT bad host", "ERROR", 500, "malformed dial string");
	at(0, "ATDT " + lo + ",tls", "ERROR", 500, "unknown dial suffix");

	// --- TLS ---
	at(0, "ATDS " + ls, "CONNECT", 5000, "ATDS, verified against the CA");
	expect(0, "HELLO\r\n", 2000, "greeting over TLS");
	check((PW(0, VTN_P_STATE) >> 32) & 1, "event: TLS");
	run_ms(200);
	send(0, "?TTYPE\r");
	expect(0, "TTYPE=VT520\r\n", 2000, "telnet over TLS");
	run_ms(300);
	send(0, "+++");
	expect(0, "OK", 1000, "escape over TLS");
	at(0, "ATH", "OK", 1000, "hang up TLS");
	at(0, "ATDS localhost:" + sp, "CONNECT", 5000, "ATDS again");
	expect(0, "HELLO", 2000, "greeting");
	PW(0, VTN_P_CTLO) = VTN_CO_RTS | (1 << 8);
	expect(0, "NO CARRIER", 1000, "DTR drop hangs up TLS");
	PW(0, VTN_P_CTLO) = VTN_CO_DTR | VTN_CO_RTS | (1 << 8);
	run_ms(10);
	at(0, "ATDS 127.0.0.1:" + sp, "NO CARRIER", 5000, "TLS name mismatch fails");
	send(0, "ATI3\r");
	expect(0, "TLS verify", 500, "ATI3 shows the verify error");
	at(0, "ATDS 127.0.0.1:" + sp + ",noverify", "CONNECT", 5000, "noverify accepts the self-signed host");
	run_ms(300);
	send(0, "+++");
	expect(0, "OK", 1000, "escape");
	at(0, "ATH", "OK", 1000, "hang up");
	vt_net_ca_file(other.c_str());
	at(0, "ATDS " + ls, "NO CARRIER", 5000, "TLS with an untrusted CA fails");
	send(0, "ATI3\r");
	expect(0, "TLS verify", 500, "verify error reported");
	vt_net_ca_file(none.c_str());
	at(0, "ATDS " + ls, "NO CARRIER", 5000, "TLS with no CA bundle fails");
	send(0, "ATI3\r");
	expect(0, "no CA bundle", 500, "ATI3 names the missing bundle");
	at(0, "ATDS " + ls + ",noverify", "CONNECT", 5000, "noverify works with no bundle");
	run_ms(300);
	send(0, "+++");
	expect(0, "OK", 1000, "escape");
	at(0, "ATZ", "OK", 1000, "ATZ hangs up");
	check(state(0) == VTN_ST_COMMAND && !dcd(0), "command state after ATZ");
	send(0, "AT\r");
	expect(0, "AT\r\r\nOK", 500, "ATZ restores echo");

	// --- raw dial on port 2 ---
	at(1, "ATS12=10", "OK", 500, "port 2 in command mode");
	at(1, "ATDT raw://" + lo, "CONNECT", 3000, "raw:// dial");
	expect(1, "HELLO\r\n", 2000, "greeting on port 2");
	check(dcd(1) && state(1) == VTN_ST_ONLINE && !((PW(1, VTN_P_STATE) >> 33) & 1), "port 2 online, no telnet");
	send(1, "hi\r");
	expect(1, "ECHO:6869", 2000, "port 2 raw data");
	run_ms(300);
	send(1, "+++");
	expect(1, "OK", 1000, "escape port 2");
	at(1, "ATH", "OK", 1000, "hang up port 2");
	at(1, "ATDT " + lo + ",raw", "CONNECT", 3000, ",raw dial");
	expect(1, "HELLO", 2000, "greeting");

	// --- new epoch (core reset) drops connections ---
	uint32_t txrd0 = (uint32_t)PW(1, VTN_P_TXRD);
	core_start(2, 2, 2, VTN_M_DIAL);
	run_ms(20);
	check(w[VTN_W_ANSWER] == (((uint64_t)VTN_ID << 32) | 2), "answer follows epoch 2");
	check(state(1) == VTN_ST_COMMAND && !dcd(1), "port 2 hung up on new epoch");
	check(txrd0 != 0 && PW(1, VTN_P_TXRD) == 0 && PW(1, VTN_P_RXWR) == 0, "counters resynced to the core's");
	at(0, "AT", "OK", 500, "port 1 answers after reset");

	// --- ATS0 ring and answer ---
	at(0, "ATS0=2", "OK", 500, "ATS0=2");
	at(0, "ATS0?", "002", 500, "S0 reads back");
	run_ms(10);
	check(PW(0, VTN_P_LISTEN) == (uint64_t)base, "S0>0 listens on base + 0, shown in +11");
	int c = cli(base);
	check(c >= 0, "caller connects");
	expect(0, "RING", 1000, "first RING");
	check(state(0) == VTN_ST_RINGING && (ctli(0) & VTN_CI_RI), "ringing state, RI high");
	run_ms(1100);
	check(!(ctli(0) & VTN_CI_RI), "RI pulses low between rings");
	expect(0, "RING", 2000, "second RING");
	expect(0, "CONNECT", 500, "answers after S0 rings");
	check(state(0) == VTN_ST_ONLINE && dcd(0) && ((PW(0, VTN_P_STATE) >> 33) & 1), "online, DCD, telnet");
	cli_expect(c, IACs("\xff\xfb\x01\xff\xfb\x03", 6), 1000, "server offers WILL ECHO, WILL SGA");
	send(0, "welcome\r\n");
	cli_expect(c, "welcome\r", 1000, "core text reaches the caller");
	cli_send(c, "typed\r\n");
	expect(0, "typed\r", 1000, "caller text reaches the core");
	{
		int c2 = cli(base);
		check(c2 >= 0 && cli_expect(c2, "port busy", 1000, "second caller refused with a message") && cli_closed(c2, 500),
			"second caller closed");
		if (c2 >= 0) close(c2);
	}
	close(c);
	expect(0, "NO CARRIER", 1000, "caller hangs up: NO CARRIER");
	check(!dcd(0) && state(0) == VTN_ST_COMMAND, "command state, DCD low");

	// --- ATA ---
	at(0, "ATS0=9", "OK", 500, "ATS0=9");
	c = cli(base);
	expect(0, "RING", 1000, "RING");
	at(0, "ATA", "CONNECT", 1000, "ATA answers by hand");
	cli_send(c, std::string("q\r\0", 3));
	expect(0, "q\r", 1000, "data after ATA");
	run_ms(300);
	send(0, "+++");
	expect(0, "OK", 1000, "escape an answered call");
	at(0, "ATH", "OK", 1000, "ATH");
	check(cli_closed(c, 1000), "ATH closes the caller");
	close(c);
	at(0, "ATA", "NO CARRIER", 500, "ATA without a call");
	c = cli(base);
	expect(0, "RING", 1000, "RING");
	close(c);
	run_ms(100);
	check(state(0) == VTN_ST_COMMAND, "caller leaving stops the ringing");
	at(0, "ATS0=0", "OK", 500, "ATS0=0");
	run_ms(10);
	check(!PW(0, VTN_P_LISTEN) && cli(base) < 0, "S0=0 closes the listener");

	// --- answer mode ---
	PW(1, VTN_P_MODE) = VTN_M_ANSWER;
	run_ms(10);
	check(state(1) == VTN_ST_LISTENING && PW(1, VTN_P_LISTEN) == (uint64_t)base + 1, "answer: listening on base + 1");
	check(!dcd(1) && (ctli(1) & VTN_CI_CTS) && !(ctli(1) & VTN_CI_DSR), "answer idle: DCD, DSR low, CTS high");
	out[1].clear(); cur[1] = 0;
	c = cli(base + 1);
	check(wait_for(is_dcd, 1, 500), "connection raises DCD");
	check((ctli(1) & VTN_CI_DSR) && state(1) == VTN_ST_ONLINE, "DSR high, online");
	cli_expect(c, IACs("\xff\xfb\x01\xff\xfb\x03\xff\xfd\x03\xff\xfd\x18\xff\xfd\x1f", 15), 1000,
		"WILL ECHO, WILL SGA, DO SGA, DO TTYPE, DO NAWS");
	cli_send(c, IACs("\xff\xfb\x18\xff\xfb\x1f\xff\xfa\x1f\x00\x84\x00\x30\xff\xf0", 15));
	cli_expect(c, IACs("\xff\xfa\x18\x01\xff\xf0", 6), 1000, "TTYPE SEND after WILL TTYPE");
	cli_send(c, IACs("\xff\xfa\x18\x00" "XTERM\xff\xf0", 11));
	run_ms(20);
	check(PW(1, VTN_P_TTYPE) == str8("XTERM"), "peer TTYPE in +12");
	check(PW(1, VTN_P_NAWS) == (132 | (48 << 16)), "peer NAWS in +13");
	cli_send(c, "root\r\n");
	cli_send(c, std::string("ls\r\0", 4));
	expect(1, "root\rls\r", 1000, "CR LF and CR NUL arrive as CR");
	send(1, std::string("login: \xff\r\n", 10));
	cli_expect(c, std::string("login: \xff\xff\r\0\n", 12), 1000, "core output: IAC doubled, CR NUL");
	check(out[1].find("RING") == std::string::npos && out[1].find("CONNECT") == std::string::npos, "no result strings to the guest");
	{
		int c2 = cli(base + 1);
		check(c2 >= 0 && cli_expect(c2, "port busy", 1000, "second connection refused") && cli_closed(c2, 500), "refused one closed");
		if (c2 >= 0) close(c2);
	}
	check(dcd(1), "first session unaffected");
	close(c);
	check(wait_for(no_dcd, 1, 1000), "peer close drops DCD");
	check(state(1) == VTN_ST_LISTENING && !PW(1, VTN_P_TTYPE), "listening again, TTYPE cleared");
	c = cli(base + 1);
	check(wait_for(is_dcd, 1, 500), "second call raises DCD");
	set_dtr(1, 0);
	check(cli_closed(c, 1000), "DTR drop closes the connection");
	check(!dcd(1) && state(1) == VTN_ST_LISTENING, "DCD low after DTR hang-up");
	close(c);
	set_dtr(1, 1);
	c = cli(base + 1);
	check(wait_for(is_dcd, 1, 500), "answers again after DTR returns");
	PW(1, VTN_P_CTLO) = VTN_CO_DTR | (3 << 8);
	cli_expect(c, IACs("\xff\xf3", 2), 1000, "core break sends IAC BRK");
	cli_send(c, IACs("\xff\xf3", 2));
	run_ms(10);
	check(((PW(1, VTN_P_CTLI) >> 8) & 0xFF) == 1, "IAC BRK from the peer bumps the break count");

	// --- flow control: RX full stops reading the socket ---
	{
		paused = true;
		std::string big = pattern(20000, 3);
		for (auto &ch : big) if ((uint8_t)ch == 0xFF || ch == '\r') ch = 'x';
		cli_send(c, big.substr(0, 8000));
		run_ms(100);
		uint32_t d = (uint32_t)PW(1, VTN_P_RXWR) - rx_rd[1];
		check(d == S, "paused core: RX ring exactly full, never over");
		paused = false;
		out[1].clear(); cur[1] = 0;
		cli_send(c, big.substr(8000));
		expect(1, big, 5000, "20000 bytes arrive intact after the pause");
	}
	close(c);
	wait_for(no_dcd, 1, 1000);

	// --- off mode ---
	PW(1, VTN_P_MODE) = VTN_M_OFF;
	run_ms(10);
	check(!PW(1, VTN_P_CTLI) && !PW(1, VTN_P_STATE) && !PW(1, VTN_P_LISTEN), "off: +5, +10, +11 zero");
	check(cli(base + 1) < 0, "off: no listener");

	// --- raw mode: pty and TCP ---
	PW(1, VTN_P_LABEL) = str8("tty51");
	PW(1, VTN_P_MODE) = VTN_M_RAW | VTN_M_RAW_TCP;
	run_ms(20);
	std::string link = ptydir + "/tty51";
	struct stat st;
	check(!lstat(link.c_str(), &st) && S_ISLNK(st.st_mode), "pty linked as <dir>/tty51");
	check(state(1) == VTN_ST_RAW && PW(1, VTN_P_LISTEN) == (uint64_t)base + 1, "raw state, TCP listener shown");
	check(!dcd(1) && (ctli(1) & VTN_CI_DSR), "slave closed: DCD low");
	int s = open(link.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
	check(s >= 0 && wait_for(is_dcd, 1, 500), "slave opened: DCD high");
	{
		struct termios t;
		check(s >= 0 && !tcgetattr(s, &t) && !(t.c_lflag & (ECHO | ICANON)) && !(t.c_oflag & OPOST), "pty is raw");
		struct winsize ws;
		check(s >= 0 && !ioctl(s, TIOCGWINSZ, &ws) && ws.ws_col == 80 && ws.ws_row == 24, "pty window 80 x 24 (+8 = 0)");
		PW(1, VTN_P_GEOM) = (48 << 16) | 132;
		run_ms(20);
		check(s >= 0 && !ioctl(s, TIOCGWINSZ, &ws) && ws.ws_col == 132 && ws.ws_row == 48, "pty window follows +8");
		PW(1, VTN_P_GEOM) = VTN_G_NOSCREEN;
		run_ms(20);
		check(s >= 0 && !ioctl(s, TIOCGWINSZ, &ws) && ws.ws_col == 0 && ws.ws_row == 0, "no screen: pty window 0 x 0");
		PW(1, VTN_P_GEOM) = 0;
		run_ms(20);
		// 8-bit transparent both ways once IXON is off, as for SLIP or PPP
		t.c_iflag &= ~IXON;
		tcsetattr(s, TCSANOW, &t);
	}
	std::string all;
	for (int i = 0; i < 256; i++) all += (char)i;
	out[1].clear(); cur[1] = 0;
	if (write(s, all.data(), all.size()) != 256) {}
	expect(1, all, 1000, "pty -> core: 256 byte values unchanged");
	send(1, all);
	{
		std::string got;
		uint64_t end = now_us() + 1000000;
		char b[512];
		while (got.size() < 256 && now_us() < end) { ssize_t n = read(s, b, sizeof b); if (n > 0) got.append(b, n); else step(); }
		check(got == all, "core -> pty: 256 byte values unchanged");
	}
	c = cli(base + 1);
	run_ms(20);
	cli_send(c, std::string("tcp\xff\r", 5));
	expect(1, std::string("tcp\xff\r", 5), 1000, "raw TCP client -> core, no telnet");
	send(1, "both");
	cli_expect(c, "both", 1000, "core -> TCP client");
	{
		char b[16] = "";
		uint64_t end = now_us() + 1000000;
		ssize_t n = -1;
		while (n <= 0 && now_us() < end) { n = read(s, b, sizeof b); if (n <= 0) step(); }
		check(n == 4 && !memcmp(b, "both", 4), "core -> pty at the same time");
	}
	{
		// a break from the core: NUL to the slave, nothing with IGNBRK
		uint64_t co = PW(1, VTN_P_CTLO);
		PW(1, VTN_P_CTLO) = (co & 0xFF) | ((co + 0x100) & 0xFF00);
		char b[8];
		uint64_t end = now_us() + 1000000;
		ssize_t n = -1;
		while (n <= 0 && now_us() < end) { n = read(s, b, sizeof b); if (n <= 0) step(); }
		check(n == 1 && b[0] == 0, "raw line break: NUL on the pty");
		struct termios t;
		tcgetattr(s, &t);
		t.c_iflag |= IGNBRK;
		tcsetattr(s, TCSANOW, &t);
		co = PW(1, VTN_P_CTLO);
		PW(1, VTN_P_CTLO) = (co & 0xFF) | ((co + 0x100) & 0xFF00);
		run_ms(20);
		send(1, "z");
		end = now_us() + 1000000;
		n = -1;
		while (n <= 0 && now_us() < end) { n = read(s, b, sizeof b); if (n <= 0) step(); }
		check(n == 1 && b[0] == 'z', "raw line break with IGNBRK: nothing");
	}
	close(s);
	run_ms(20);
	check(dcd(1), "TCP client keeps DCD with the slave closed");
	close(c);
	check(wait_for(no_dcd, 1, 1000), "both gone: DCD low");
	set_dtr(1, 0);
	check(!lstat(link.c_str(), &st), "DTR low does not close the pty");
	set_dtr(1, 1);
	PW(1, VTN_P_MODE) = VTN_M_RAW;
	run_ms(10);
	check(!PW(1, VTN_P_LISTEN) && cli(base + 1) < 0, "raw without bit 3: no TCP listener");
	core_start(3, 2, 2, VTN_M_DIAL);
	PW(1, VTN_P_LABEL) = str8("tty51");
	PW(1, VTN_P_MODE) = VTN_M_RAW;
	run_ms(10);
	check(!lstat(link.c_str(), &st), "new epoch keeps the pty of an unchanged raw port");
	PW(1, VTN_P_LABEL) = str8("tty52");
	run_ms(10);
	check(lstat(link.c_str(), &st) && !lstat((ptydir + "/tty52").c_str(), &st), "label change moves the link");
	PW(1, VTN_P_MODE) = VTN_M_OFF;
	run_ms(10);
	check(lstat((ptydir + "/tty52").c_str(), &st), "mode off removes the link");

	// --- 24 ports, 1 KB rings ---
	core_start(4, 24, 0, VTN_M_ANSWER);
	run_ms(30);
	{
		int ok = 1;
		for (int p = 0; p < 24; p++) ok &= PW(p, VTN_P_LISTEN) == (uint64_t)(base + p) && state(p) == VTN_ST_LISTENING;
		check(ok && present(), "24 ports, 1 KB: all listening on base + p");
		int a = cli(base), z = cli(base + 23);
		check(wait_for(is_dcd, 0, 500) && wait_for(is_dcd, 23, 500), "ports 0 and 23 connected");
		std::string pa = pattern(5000, 1), pz = pattern(5000, 2);
		for (auto &ch : pa) if ((uint8_t)ch == 0xFF || ch == '\r') ch = 'a';
		for (auto &ch : pz) if ((uint8_t)ch == 0xFF || ch == '\r') ch = 'z';
		out[0].clear(); cur[0] = 0; out[23].clear(); cur[23] = 0;
		cli_send(a, pa);
		cli_send(z, pz);
		expect(0, pa, 3000, "port 0: 5000 bytes through a 1 KB ring");
		expect(23, pz, 3000, "port 23: 5000 bytes through a 1 KB ring");
		cli_expect(a, IACs("\xff\xfd\x1f", 3), 500, "port 0 negotiates");
		send(23, pz);
		cli_expect(z, pz, 3000, "port 23: 5000 bytes core -> client");
		check(VTN_RX_OFF(23, 1024u) + 1024 == 0xD000, "S8000 layout ends at 0xD000");
		close(a);
		close(z);
	}

	// --- 15 ports at 2 KB, 7 at 4 KB, raw TCP ---
	for (int code = 1; code <= 2; code++)
	{
		int n = code == 1 ? 15 : 7;
		core_start(5 + code, n, code, VTN_M_RAW | VTN_M_RAW_TCP);
		run_ms(30);
		int z = cli(base + n - 1);
		run_ms(20);
		std::string pz = pattern(3 * (int)S + 17, code);
		out[n - 1].clear(); cur[n - 1] = 0;
		cli_send(z, pz);
		char what[64];
		snprintf(what, sizeof what, "%d ports at %u: last port carries %zu bytes", n, (unsigned)S, pz.size());
		expect(n - 1, pz, 3000, what);
		send(n - 1, pz);
		snprintf(what, sizeof what, "%d ports at %u: core -> client", n, (unsigned)S);
		cli_expect(z, pz, 3000, what);
		close(z);
	}

	// --- stale header, FPGA reload, restart ---
	core_start(9, 2, 2, VTN_M_RAW | VTN_M_RAW_TCP);
	run_ms(20);
	check(present() && !lstat((ptydir + "/tty0").c_str(), &st), "epoch 9 up, raw pty tty0");
	c = cli(base);
	run_ms(10);
	vt_net_purge(w);   // vt-netd starting, or the FPGA leaving user mode
	vt_net_reset();
	check(!w[VTN_W_ANSWER] && !w[VTN_W_MAGIC], "purge clears answer and magic");
	check(cli_closed(c, 500), "reload hangs up the TCP client");
	close(c);
	check(lstat((ptydir + "/tty0").c_str(), &st) && cli(base) < 0, "reload removes ptys and listeners");
	uint64_t beat = w[VTN_W_BEAT];
	run_ms(20);
	check(!present() && w[VTN_W_BEAT] == beat, "stale header is not served");
	w[VTN_W_MAGIC] = VTN_MAGIC;   // the core's periodic rewrite
	run_ms(20);
	check(present() && (w[VTN_W_ANSWER] & 0xFF) == 9, "the core's rewrite brings the bridge back, same epoch");

	flow_tests();
	ssh_tests(dir);

	// --- clean exit ---
	vt_net_stop(w);
	check(!w[VTN_W_ANSWER] && w[VTN_W_MAGIC] == VTN_MAGIC, "stop clears the answer only");
	check(lstat((ptydir + "/tty0").c_str(), &st) && cli(base) < 0, "stop removes ptys and listeners");

	printf("worst service pass %llu us\n", (unsigned long long)worst_us);
	printf("%d/%d checks passed\n", checks - fails, checks);
	return fails ? 1 : 0;
}
