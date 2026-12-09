// Unit test for the SSU engine: a scripted terminal talks to the host side.
#include <stdio.h>
#include <string.h>
#include <string>
#include <vector>

#include "../vt_ssu.h"

static int fails, checks;

#define CHECK(c) do { checks++; if (!(c)) { fails++; printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); } } while (0)
#define EQ(a, b) do { checks++; std::string _a = (a), _b = (b); if (_a != _b) { fails++; \
	printf("FAIL %s:%d: %s\n  got  %s\n  want %s\n", __FILE__, __LINE__, #a, show(_a).c_str(), show(_b).c_str()); } } while (0)

static std::string show(const std::string &s)
{
	std::string o;
	for (unsigned char c : s)
	{
		char b[8];
		if (c == SSU_DC4) o += "<DC4>";
		else if (c == SSU_FS) o += "<FS>";
		else if (c == SSU_US) o += "<US>";
		else if (c < 0x20 || c > 0x7E) { snprintf(b, sizeof b, "<%02X>", c); o += b; }
		else o += (char)c;
	}
	return o;
}

// Host side events.
static std::string got[SSU_MAX + 1];
static std::string log_;
static int space_[SSU_MAX + 1];
static int refuse;

static void ev_data(void *, int sid, const uint8_t *d, int n) { got[sid].append((const char *)d, n); }
static int ev_open(void *, int sid, const char *name)
{
	char b[64];
	snprintf(b, sizeof b, "open%d:%s ", sid, name);
	log_ += b;
	return sid != refuse;
}
static void ev_close(void *, int sid, int err)
{
	char b[32];
	snprintf(b, sizeof b, "close%d:%d ", sid, err);
	log_ += b;
}
static void ev_reset(void *, int sid) { log_ += "reset" + std::to_string(sid) + " "; }
static void ev_brk(void *, int sid) { log_ += "break" + std::to_string(sid) + " "; }
static void ev_link(void *, int up) { log_ += up ? "up " : "down "; }
static int ev_space(void *, int sid) { return space_[sid]; }

static const ssu_ops ops = { NULL, ev_data, ev_open, ev_close, ev_reset, ev_brk, ev_link, ev_space };

static ssu E;
static uint64_t now;

// Terminal side: commands it sends.
static std::string cmd(const char *s) { return ssu_cmd((uint8_t)s[0], s + 1); }
static void feed(const std::string &s) { ssu_input(&E, (const uint8_t *)s.data(), (int)s.size(), now); }
static void tcmd(const char *s) { feed(cmd(s)); }

// Terminal side decoder: host output as "cmd" tokens and "N:data" runs.
static int tsel;
static std::vector<std::string> decode(const std::string &o)
{
	std::vector<std::string> v;
	std::string run;
	auto flush = [&]() { if (!run.empty()) v.push_back(std::to_string(tsel) + ":" + run); run.clear(); };
	for (size_t i = 0; i < o.size(); i++)
	{
		uint8_t b = o[i];
		if (b == SSU_DC4 && i + 1 < o.size() && strchr("QST", o[i + 1]))
		{
			run += (char)(o[i + 1] == 'Q' ? SSU_DC1 : o[i + 1] == 'S' ? SSU_DC3 : SSU_DC4);
			i++;
		}
		else if (b == SSU_DC4)
		{
			flush();
			size_t e = o.find((char)SSU_FS, i);
			if (e == std::string::npos) { v.push_back("TRUNC"); break; }
			std::string c = o.substr(i + 1, e - i - 1);
			if (c[0] == SSU_SELECT) tsel = c[1] - '@';
			v.push_back(c);
			i = e;
		}
		else run += (char)b;
	}
	flush();
	return v;
}

static std::string drain(int chunk = 4096)
{
	std::string o;
	uint8_t buf[4096];
	int n;
	while ((n = ssu_output(&E, buf, chunk)) > 0) o.append((const char *)buf, n);
	return o;
}

static std::string join(const std::vector<std::string> &v)
{
	std::string s;
	for (auto &x : v) s += (s.empty() ? "" : " | ") + x;
	return s;
}

static std::string out() { return join(decode(drain())); }

static std::string cred(int sid, unsigned n)
{
	std::string c = ssu_credits(sid, n);
	return c.substr(1, c.size() - 2);
}

static void start(const ssu_dialect *d)
{
	ssu_init(&E, d, &ops);
	for (int i = 0; i <= SSU_MAX; i++) { got[i].clear(); space_[i] = 4096; }
	log_.clear();
	refuse = 0;
	tsel = 0;
	now = 1000;
}

static void test_credits()
{
	EQ(cred(2, 64), "+B\"@");
	CHECK(ssu_credits_decode("B\"@") == 64);
	for (unsigned n : { 0u, 1u, 31u, 32u, 1023u, 1024u, 2048u, 32767u, 32768u, 65535u })
		CHECK(ssu_credits_decode(cred(1, n).substr(1)) == (long)n);
	CHECK(ssu_credits_decode("A") == -1);
	CHECK(ssu_credits_decode("A@ ") == -1);
	CHECK(ssu_credits_decode("A!!!@") == -1);
}

// VT520 handshake: the host probes, the terminal answers with its maximum.
static void enable520()
{
	start(&ssu_vt520);
	ssu_probe(&E, now);
	EQ(out(), "!@AB");
	CHECK(E.link == SSU_L_PROBING);
	tcmd("!AAD");
	EQ(out(), "=!a@");
	EQ(log_, "up ");
	CHECK(E.link == SSU_L_ON && E.nsess == 4);
}

// Enable handshake and four opens, VT520 dialect.
static void up4()
{
	enable520();
	space_[1] = 4096; space_[2] = 1000; space_[3] = 100; space_[4] = 4096;
	tcmd("\"A\x1fshell\x1f");
	tcmd("\"B\x1f\x1f");
	tcmd("\"C\x1fhost:23\x1f");
	tcmd("\"D\x1f\x1f");
	EQ(log_, "up open1:shell open2: open3:host:23 open4: ");
	EQ(out(), "=\"A@ | " + cred(1, 2048) + " | =\"B@ | " + cred(2, 1000) + " | =\"C@ | " + cred(3, 100) +
		" | =\"D@ | " + cred(4, 2048));
	for (int i = 1; i <= 4; i++) CHECK(ssu_is_open(&E, i));
	log_.clear();
}

static void test_enable_vt420()
{
	start(&ssu_vt420);
	tcmd("!@AB");
	EQ(out(), "!AAB");
	tcmd("=!a@");
	tcmd("\"C@");               // beyond two sessions
	EQ(out(), "=\"Ce");
	EQ(log_, "up ");
	// A terminal offering four still gets two.
	start(&ssu_vt420);
	tcmd("!@AD");
	EQ(out(), "!AAB");
}

static void test_data_in()
{
	enable520();
	feed("zz");                 // no session yet: dropped
	CHECK(E.st.dropped == 2);
	up4();
	tcmd("#B");
	feed("hello");
	tcmd("#D");
	feed(std::string("a\x14Tb\x14Q\x14S", 8));
	tcmd("#B");
	feed("!");
	EQ(got[2], "hello!");
	EQ(got[4], std::string("a\x14" "b\x11\x13"));
	EQ(out(), "=#B@ | =#D@ | =#B@");
	CHECK(E.s[2].rx_granted == 1000 - 6);
	CHECK(E.s[4].rx_granted == 2048 - 5);
	// Open selects the first session when nothing is selected yet.
	up4();
	feed("x");
	EQ(got[1], "x");
}

static void test_data_out()
{
	up4();
	uint8_t big[300];
	for (int i = 0; i < 300; i++) big[i] = 'a' + i % 26;
	CHECK(ssu_room(&E, 1) == 0);
	CHECK(ssu_write(&E, 1, big, 10) == 0);
	tcmd(cred(1, 100).c_str());
	tcmd(cred(3, 10).c_str());
	CHECK(ssu_room(&E, 1) == 100);
	CHECK(ssu_write(&E, 1, big, 300) == 100);
	CHECK(ssu_write(&E, 3, (const uint8_t *)"0123456789ABC", 13) == 10);
	CHECK(ssu_room(&E, 1) == 0 && ssu_room(&E, 3) == 0);
	CHECK(ssu_pending_out(&E) == 110);
	std::string a((const char *)big, 64), b((const char *)big + 64, 36);
	EQ(out(), "#A | 1:" + a + " | #C | 3:0123456789 | #A | 1:" + b);
	CHECK(E.s[1].tx_credit == 0 && E.s[3].tx_credit == 0);
	EQ(out(), "");
	// Same session again: no SELECT.
	tcmd(cred(1, 3).c_str());
	CHECK(ssu_write(&E, 1, (const uint8_t *)"\x11\x13\x14", 3) == 3);
	std::string o = drain();
	EQ(o, std::string("\x14Q\x14S\x14T"));
	// Small output buffers never split an escape or a SELECT.
	tcmd(cred(2, 6).c_str());
	ssu_write(&E, 2, (const uint8_t *)"\x14\x14x\x14yz", 6);
	o = drain(5);
	EQ(o, std::string("\x14#B\x1c\x14T\x14Tx\x14Tyz"));
}

static void test_xoff()
{
	up4();
	tcmd(cred(1, 10).c_str());
	ssu_write(&E, 1, (const uint8_t *)"abc", 3);
	feed("\x13");
	EQ(drain(), "");
	// Link XON/XOFF inside a command and inside data are not data.
	feed(std::string("\x14#\x11" "A\x1c", 5));
	feed("x\x13y");
	EQ(got[1], "xy");
	CHECK(E.xoff);
	feed("\x11");
	EQ(out(), "=#A@ | #A | 1:abc");
}

static void test_rx_credits()
{
	up4();
	tcmd("#C");                  // granted 100
	out();
	feed(std::string(90, 'c'));
	CHECK(E.s[3].rx_granted == 10);
	space_[3] = 100;
	ssu_poll(&E, now);
	EQ(out(), cred(3, 90));      // top-up to the free space
	CHECK(E.s[3].rx_granted == 100);
	// Beyond the grant: data still delivered, ZERO, then fresh credits.
	feed(std::string(105, 'd'));
	CHECK(E.st.overrun == 5);
	CHECK(got[3].size() == 195);
	EQ(out(), "0C");
	ssu_poll(&E, now);
	EQ(out(), "");               // no grant while ZERO is unanswered
	space_[3] = 50;
	tcmd("=0C@");
	EQ(out(), cred(3, 50));
	// No space, no grant.
	up4();
	space_[2] = 0;
	tcmd("#B");
	feed(std::string(1000, 'b'));
	ssu_poll(&E, now);
	EQ(out(), "=#B@");
	space_[2] = 300;
	ssu_poll(&E, now);
	EQ(out(), cred(2, 300));
}

static void test_verify()
{
	// VT420: REPORT, ZERO, credits after the ZERO's REPORT.
	start(&ssu_vt420);
	tcmd("!@AB");
	tcmd("=!a@");
	tcmd("\"B@");
	out();
	space_[2] = 500;
	feed("x");
	tcmd("-B");
	EQ(out(), "=-B@ | 0B");
	tcmd("=0B@");
	EQ(out(), cred(2, 500));
	CHECK(E.s[2].rx_granted == 500);
	tcmd("-F");
	EQ(out(), "=-Fe");
	// VT520: the same, as it answers a host VERIFY itself.
	up4();
	space_[2] = 500;
	tcmd("-B");
	EQ(out(), "=-B@ | 0B");
	tcmd("=0B@");
	EQ(out(), cred(2, 500));
	CHECK(E.s[2].rx_granted == 500);
	tcmd("-F");
	EQ(out(), "=-Fa");
	// Host side: blocked on zero credits, VERIFY after verify_ms.
	CHECK(ssu_write(&E, 4, (const uint8_t *)"zz", 2) == 0);
	ssu_poll(&E, now);
	EQ(out(), "");
	now += E.verify_ms;
	ssu_poll(&E, now);
	EQ(out(), "-D");
	// The VT520's answer: REPORT, ZERO, a grant at once and another after
	// our REPORT; the second replaces the first.
	tcmd("=-D@");
	tcmd("0D");
	EQ(out(), "=0D@");
	tcmd(cred(4, 200).c_str());
	CHECK(ssu_write(&E, 4, (const uint8_t *)"zz", 2) == 0);
	tcmd(cred(4, 5).c_str());
	CHECK(E.s[4].tx_credit == 5);
	EQ(out(), "");
	now += E.zero_ms;
	ssu_poll(&E, now);
	CHECK(ssu_write(&E, 4, (const uint8_t *)"zz", 2) == 2);
	tcmd(cred(4, 1).c_str());
	CHECK(E.s[4].tx_credit == 6);
	EQ(out(), "#D | 4:zz");
	now += E.verify_ms * 2;
	ssu_poll(&E, now);
	EQ(out(), "");
}

static void test_reset()
{
	up4();
	tcmd(cred(1, 50).c_str());
	tcmd(cred(2, 50).c_str());
	ssu_write(&E, 1, (const uint8_t *)"lost", 4);
	tcmd("*A");
	EQ(log_, "reset1 ");
	CHECK(ssu_room(&E, 1) == 0 && E.s[1].txq.empty());
	CHECK(ssu_room(&E, 2) == 50);
	EQ(out(), "=*A@ | " + cred(1, 2048));
	log_.clear();
	tcmd("*@");
	EQ(log_, "reset1 reset2 reset3 reset4 ");
	CHECK(ssu_room(&E, 2) == 0);
	EQ(out(), "=*@@ | " + cred(1, 2048) + " | " + cred(2, 1000) + " | " + cred(3, 100) + " | " + cred(4, 2048));
	for (int i = 1; i <= 4; i++) CHECK(ssu_is_open(&E, i));
}

static void test_retry()
{
	// Lost REPORT for the host's CLOSE: resent, then quiet once acked.
	up4();
	ssu_close(&E, 3, 0, now);
	CHECK(!ssu_is_open(&E, 3));
	EQ(out(), ".C@");
	now += E.d->retry_ms - 1;
	ssu_poll(&E, now);
	EQ(out(), "");
	now += 1;
	ssu_poll(&E, now);
	EQ(out(), ".C@");
	CHECK(E.st.retries == 1);
	tcmd("=.C@");
	now += 10000;
	ssu_poll(&E, now);
	EQ(out(), "");
	// Held by XOFF: no retry counted.
	ssu_close(&E, 4, 1, now);
	feed("\x13");
	now += 5000;
	ssu_poll(&E, now);
	CHECK(E.st.retries == 1);
	feed("\x11");
	EQ(out(), ".Da");
	// Enable answer never acked: three resends, then the link is lost.
	start(&ssu_vt420);
	tcmd("!@AB");
	EQ(out(), "!AAB");
	for (int i = 0; i < 3; i++)
	{
		now += 2500;
		ssu_poll(&E, now);
		EQ(out(), "!AAB");
	}
	now += 2500;
	ssu_poll(&E, now);
	EQ(out(), "");
	CHECK(E.link == SSU_L_OFF && E.st.lost == 1);
}

static void test_bad()
{
	up4();
	tcmd("$A");                  // unknown op: ignored
	tcmd("9");
	CHECK(E.st.unknown == 2);
	EQ(out(), "");
	tcmd("#E");                  // no such session
	tcmd("#");                   // no id
	tcmd("?C");
	tcmd("?@");
	EQ(out(), "=#Ea | =?C@ | =?@a");
	CHECK(E.st.bad >= 1);
	// DC4 with an unknown letter is data; DC4 inside a command restarts.
	tcmd("#A");
	out();
	feed("\x14X");
	feed(std::string("\x14#B\x14#C\x1c", 7));
	feed("q");
	EQ(got[1], "\x14X");
	EQ(got[3], "q");
	EQ(out(), "=#C@");
	// Overlong command dropped whole; next command fine.
	feed("\x14#" + std::string(100, 'A') + "\x1c");
	EQ(out(), "");
	tcmd("+A!");                 // malformed credits
	CHECK(ssu_room(&E, 1) == 0);
	// Report for nothing outstanding.
	tcmd("=\"A@");
	EQ(out(), "");
	// Refused open.
	refuse = 3;
	tcmd(".C@");
	tcmd("\"C@");
	EQ(out(), "=.C@ | =\"Ca");
	CHECK(!ssu_is_open(&E, 3));
}

static void test_sessions()
{
	up4();
	tcmd(":B");
	tcmd(".D@");
	tcmd(".A@");
	EQ(log_, "break2 close4:0 close1:0 ");
	EQ(out(), "=.D@ | =.A@");
	CHECK(ssu_room(&E, 1) == 0);
	// Host-side open.
	CHECK(ssu_open(&E, 1, "mail", now));
	CHECK(!ssu_open(&E, 2, NULL, now)); // already open
	EQ(out(), "\"A\x1fmail\x1f");
	CHECK(!ssu_is_open(&E, 1));
	space_[1] = 77;
	tcmd("=\"A@");
	CHECK(ssu_is_open(&E, 1));
	EQ(out(), cred(1, 77));
	ssu_open(&E, 4, "x", now);
	out();
	log_.clear();
	tcmd("=\"De");
	EQ(log_, "close4:1 ");
	log_.clear();
	tcmd("/@@@");
	EQ(log_, "close1:0 close2:0 close3:0 down ");
	EQ(out(), "=/a@");
	CHECK(E.link == SSU_L_OFF);
}

static void test_restore()
{
	// VT420 restarts: its PROBE gets "sessions live", it asks for a restore.
	start(&ssu_vt420);
	tcmd("!@AB");
	tcmd("=!a@");
	tcmd("\"A\x1fshell\x1f");
	tcmd("\"B@");
	out();
	ssu_restart(&E);
	EQ(log_, "up open1:shell open2: down ");
	log_.clear();
	tcmd("!@AB");
	EQ(out(), "!BAB");
	tcmd("=!a@");
	tcmd(";");
	EQ(out(), "=;a@ | < | \"A\x1fshell\x1f | \"B@ | >");
	tcmd("=<a@");
	tcmd("=\"A@");
	tcmd("=\"B@");
	tcmd("=>a@");
	EQ(out(), cred(1, 2048) + " | " + cred(2, 2048));
	EQ(log_, "up ");
	CHECK(E.npend == 0 && !E.restoring);
	// Host restarted while the VT520 kept its sessions: the terminal
	// restores and waits for each REPORT.
	start(&ssu_vt520);
	ssu_probe(&E, now);
	EQ(out(), "!@AB");
	tcmd("!BAD");
	EQ(out(), "=!a@ | ;");
	EQ(log_, "up ");
	tcmd("=;a@");
	tcmd("<");
	tcmd("\"A\x1fshell\x1f");
	tcmd("\"B\x1f\x1f");
	tcmd(">");
	EQ(out(), "=<a@ | =\"A@ | " + cred(1, 2048) + " | =\"B@ | " + cred(2, 2048) + " | =>a@");
	EQ(log_, "up open1:shell open2: ");
	CHECK(E.npend == 0);
	// A second restore that lists only B: A is gone.
	log_.clear();
	ssu_probe(&E, now);
	tcmd("!BAD");
	tcmd("=;a@");
	tcmd("<");
	tcmd("\"B\x1f\x1f");
	tcmd(">");
	out();
	EQ(log_, "down up close1:1 ");
	CHECK(!ssu_is_open(&E, 1) && ssu_is_open(&E, 2));
}

// The VT520 exchange captured from its ROM (docs/vt-net-protocol.md, TD/SMP),
// replayed against the engine.
static void test_capture()
{
	start(&ssu_vt520);
	ssu_probe(&E, now);
	EQ(out(), "!@AB");
	tcmd("!AAD");
	EQ(out(), "=!a@");
	// Caps Lock + kp2: S2 gets wire ID A; empty name is US US.
	tcmd("\"A\x1f\x1f");
	EQ(out(), "=\"A@ | " + cred(1, 2048));
	tcmd("+A&H");
	CHECK(E.s[1].tx_credit == 200);
	// S3's OPEN is resent after 2 s when its REPORT is lost: same answer.
	tcmd("\"B\x1f\x1f");
	out();
	now += 2000;
	tcmd("\"B\x1f\x1f");
	EQ(out(), "=\"B@ | " + cred(2, 2048));
	tcmd("+B&H");
	tcmd("\"C\x1ftelnet:host1\x1f");
	tcmd("\"D\x1f\x1f");
	EQ(out(), "=\"C@ | " + cred(3, 2048) + " | =\"D@ | " + cred(4, 2048));
	EQ(log_, "up open1: open2: open3:telnet:host1 open4: ");
	tcmd("+C&H");
	tcmd("+D&H");
	// First key in S4: SELECT, then data.
	tcmd("#D");
	EQ(out(), "=#D@");
	feed("x");
	feed("x");
	EQ(got[4], "xx");
	// VERIFY after its last credit: REPORT, ZERO, credits on its REPORT.
	tcmd("-D");
	EQ(out(), "=-D@ | 0D");
	tcmd("=0D@");
	EQ(out(), cred(4, 2048));
	// Host data to each session; the terminal acks the SELECTs.
	ssu_write(&E, 1, (const uint8_t *)"1 to S2\r\n", 9);
	ssu_write(&E, 2, (const uint8_t *)"2 to S3\r\n", 9);
	ssu_write(&E, 3, (const uint8_t *)"3 to S1\r\n", 9);
	ssu_write(&E, 4, (const uint8_t *)"4 to S4\r\n", 9);
	EQ(out(), "#A | 1:1 to S2\r\n | #B | 2:2 to S3\r\n | #C | 3:3 to S1\r\n | #D | 4:4 to S4\r\n");
	tcmd("=#A@");
	tcmd("=#B@");
	tcmd("=#C@");
	tcmd("=#D@");
	// Top-ups during a burst to S4 (243 bytes against 191 left).
	std::string burst;
	for (int i = 0; i < 3; i++) burst += std::string("0123456789012345678901234567890123456789012345678901234567890123456789012345678\r\n");
	int took = ssu_write(&E, 4, (const uint8_t *)burst.data(), (int)burst.size());
	CHECK(took == 191);
	out();
	for (const char *t : { "+D!I", "+D!Z", "+D\"M", "+D!Y" }) tcmd(t);
	CHECK(E.s[4].tx_credit == 41 + 58 + 77 + 57);
	CHECK(ssu_write(&E, 4, (const uint8_t *)burst.data() + took, (int)burst.size() - took) == 52);
	EQ(out(), "4:" + burst.substr(took));
	// The terminal's DISABLE closes everything.
	tcmd("/@@@");
	EQ(out(), "=/a@");
	EQ(log_, "up open1: open2: open3:telnet:host1 open4: close1:0 close2:0 close3:0 close4:0 down ");
	// The terminal's REPORT errors are 'a'; the host's are too.
	up4();
	tcmd("?E");
	tcmd("#E");
	EQ(out(), "=?Ea | =#Ea");
	// Host CLOSE, then the terminal reopens: the lowest free letter again.
	ssu_close(&E, 1, 0, now);
	EQ(out(), ".A@");
	tcmd("=.A@");
	CHECK(ssu_open(&E, 0, NULL, now) == 1);
	EQ(out(), "\"A\x1f\x1f");
	tcmd("=\"A@");
	CHECK(ssu_open(&E, 0, NULL, now) == 0);  // all four in use
}

// RIS: the VT520 drops TD/SMP silently and ends with XON; the host probes
// again and the sessions start over from A.
static void test_ris()
{
	up4();
	feed("\x13");
	feed("\x11");               // XON after XOFF: flow control only
	CHECK(E.link == SSU_L_ON && E.st.reprobe == 0);
	feed(std::string("\x14=#", 3)); // cut by the RIS
	feed("\x11");
	CHECK(E.st.reprobe == 1 && E.link == SSU_L_PROBING);
	EQ(out(), "!@AB");
	EQ(log_, "down ");
	tcmd("!AAD");
	EQ(out(), "=!a@");
	EQ(log_, "down close1:1 close2:1 close3:1 close4:1 up ");
	for (int i = 1; i <= 4; i++) CHECK(!ssu_is_open(&E, i));
	tcmd("\"A\x1f\x1f");
	CHECK(ssu_is_open(&E, 1));
	// The VT420 keeps its link on XON.
	start(&ssu_vt420);
	tcmd("!@AB");
	tcmd("=!a@");
	feed("\x11");
	CHECK(E.link == SSU_L_ON && E.st.reprobe == 0);
}

// Host leaves: DISABLE goes out alone, no REPORT is awaited.
static void test_disable()
{
	up4();
	ssu_write(&E, 1, (const uint8_t *)"queued", 6);
	CHECK(ssu_disable(&E) == 1);
	EQ(out(), "/@@@");
	EQ(log_, "down ");
	CHECK(E.link == SSU_L_OFF && E.npend == 0);
	for (int i = 1; i <= 4; i++) CHECK(!ssu_is_open(&E, i));
	now += 10000;
	ssu_poll(&E, now);
	EQ(out(), "");
	CHECK(ssu_disable(&E) == 0);
	// Not enabled yet: nothing to send.
	start(&ssu_vt520);
	ssu_probe(&E, now);
	out();
	CHECK(ssu_disable(&E) == 0);
	EQ(out(), "");
}

// SEND_BREAK from the terminal: to an open session, no REPORT.
static void test_break()
{
	up4();
	tcmd(":B");
	tcmd(":F");
	EQ(log_, "break2 ");
	EQ(out(), "");
	tcmd(".B@");
	out();
	log_.clear();
	tcmd(":B");
	EQ(log_, "");
}

int main()
{
	test_credits();
	test_enable_vt420();
	test_data_in();
	test_data_out();
	test_xoff();
	test_rx_credits();
	test_verify();
	test_reset();
	test_retry();
	test_bad();
	test_sessions();
	test_restore();
	test_capture();
	test_ris();
	test_disable();
	test_break();
	printf("vt_ssu_test: %d checks, %d failed\n", checks, fails);
	return fails != 0;
}
