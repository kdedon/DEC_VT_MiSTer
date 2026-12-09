// vt-netd inside a bench (netd_host.h).  The library runs unchanged; only
// its clock is the simulation's, so its timers (DSR wait, hold, retries)
// keep their machine-time meaning however slowly the model runs.
//
// Peer script, one action per line, '#' starts a comment:
//   <ms> <link> text <text>     write the text (C escapes \r \n \e \xNN \\)
//   <ms> <link> burst <n>       write n bytes: 64-byte lines "<link> NNNN ...\r\n"
//   <ms> <link> close           close the link once its text is written; not reopened
//   <ms> - rxwin <n>            vt-netd's --rx-window (0: from the line's rate)
// <link> is a pty link name, e.g. comm1 or comm1.s2.  The peer keeps every
// link open while it exists and logs what it reads.  Lines appended while
// the bench runs are read every 100 ms.
//
// Log lines: "<ms> T> ..." terminal to host, "<ms> H< ..." host to terminal
// (commands decoded, data in runs per session ID, bare DC1/DC3 as XON/XOFF),
// "<ms> P> <link> n" peer writes, "<ms> P< <link> n "text"" peer reads,
// "<ms> netd: ..." vt-netd's own messages.
#include "netd_host.h"
#include "vt_net.h"
#include <cerrno>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

FILE* lg = stdout;
std::string dir;
uint64_t now_us, last_ms = ~0ull;

struct act { uint64_t ms; std::string link, verb, arg; };
std::vector<act> acts;
size_t iact;

struct link {
	std::string name;
	int fd = -1;
	bool shut = false;        // closed by the script
	std::string out;          // bytes still to write
	uint64_t nin = 0, nout = 0;
};
std::vector<link> links;

link& find(const std::string& n)
{
	for (auto& l : links)
		if (l.name == n) return l;
	links.push_back(link());
	links.back().name = n;
	return links.back();
}

double ms_of(uint64_t us) { return us / 1000.0; }

std::string vis(const std::string& s)
{
	std::string o;
	char b[8];
	for (unsigned char c : s) {
		if (c == 0x14) o += "DC4 ";
		else if (c == 0x1C) o += " FS";
		else if (c == 0x1F) o += "<US>";
		else if (c >= 0x20 && c < 0x7F) o += char(c);
		else { snprintf(b, sizeof b, "<%02X>", c); o += b; }
	}
	return o;
}

std::string unesc(const std::string& s)
{
	std::string o;
	for (size_t i = 0; i < s.size(); i++) {
		if (s[i] != '\\' || i + 1 == s.size()) { o += s[i]; continue; }
		char c = s[++i];
		if (c == 'r') o += '\r';
		else if (c == 'n') o += '\n';
		else if (c == 'e') o += '\x1b';
		else if (c == 'x' && i + 2 < s.size()) { o += char(strtol(s.substr(i + 1, 2).c_str(), nullptr, 16)); i += 2; }
		else o += c;
	}
	return o;
}

// line decoder, one per direction
struct dec {
	const char* tag;
	explicit dec(const char* t) : tag(t) {}
	int st = 0;               // 0 data, 1 after DC4, 2 in a command
	std::string cmd, run;
	int sel = 0;              // wire ID the data belongs to (last SELECT)
	uint64_t cmd_us = 0, run_us = 0, last_us = 0;
	void flush()
	{
		if (run.empty()) return;
		fprintf(lg, "%10.3f %s data %c %zu \"%s\"\n", ms_of(run_us), tag, sel ? '@' + sel : '-', run.size(),
			vis(run).c_str());
		run.clear();
	}
	void data(uint8_t b, uint64_t us)
	{
		if (!run.empty() && us - last_us > 50000) flush();
		if (run.empty()) run_us = us;
		run += char(b);
		last_us = us;
		if (run.size() == 64) flush();
	}
	void byte(uint8_t b, uint64_t us)
	{
		if (b == 0x11 || b == 0x13) {
			flush();
			fprintf(lg, "%10.3f %s %s\n", ms_of(us), tag, b == 0x11 ? "XON" : "XOFF");
			return;
		}
		if (st == 0) {
			if (b == 0x14) { st = 1; cmd_us = us; }
			else data(b, us);
		} else if (st == 1) {
			st = 0;
			if (b == 'Q') data(0x11, us);
			else if (b == 'S') data(0x13, us);
			else if (b == 'T') data(0x14, us);
			else if (b >= '!' && b <= '?') { st = 2; cmd.assign(1, char(b)); }
			else { flush(); fprintf(lg, "%10.3f %s bad DC4 <%02X>\n", ms_of(us), tag, b); }
		} else if (b == 0x1C) {
			st = 0;
			flush();
			fprintf(lg, "%10.3f %s DC4 %s FS\n", ms_of(cmd_us), tag, vis(cmd).c_str());
			if (cmd[0] == '#' && cmd.size() > 1) sel = cmd[1] - '@';
			if (cmd[0] == '/' || (cmd[0] == '!' && cmd.size() > 1 && cmd[1] == '@')) sel = 0;
		} else if (b == 0x14) {
			flush();
			fprintf(lg, "%10.3f %s cut DC4 %s\n", ms_of(cmd_us), tag, vis(cmd).c_str());
			st = 1;
			cmd_us = us;
		} else if (cmd.size() < 200) cmd += char(b);
	}
};
dec d_t("T>"), d_h("H<");

void netd_log(const char* fmt, va_list ap)
{
	fprintf(lg, "%10.3f netd: ", ms_of(now_us));
	vfprintf(lg, fmt, ap);
}

// Script lines, including those added while the bench runs (between
// snapshot windows); they must be in time order.
std::string spath;
long soff;
std::string spart;
void load()
{
	FILE* f = fopen(spath.c_str(), "r");
	if (!f) return;
	fseek(f, soff, SEEK_SET);
	int ch;
	while ((ch = fgetc(f)) != EOF) {
		soff++;
		if (ch != '\n') { spart += char(ch); continue; }
		std::string ln = spart;
		spart.clear();
		const char* p = ln.c_str();
		while (*p == ' ' || *p == '\t') p++;
		if (!*p || *p == '#') continue;
		act a;
		char lk[64], vb[16];
		int off = 0;
		unsigned long long ms;
		if (sscanf(p, "%llu %63s %15s %n", &ms, lk, vb, &off) < 3) { fprintf(stderr, "netd_host: bad line %s\n", p); exit(1); }
		a.ms = ms;
		a.link = lk;
		a.verb = vb;
		a.arg = p + off;
		if (a.verb != "text" && a.verb != "burst" && a.verb != "close" && a.verb != "rxwin") { fprintf(stderr, "netd_host: bad verb %s\n", vb); exit(1); }
		if (a.verb != "rxwin") find(a.link);
		acts.push_back(a);
	}
	fclose(f);
}

void peer(uint64_t ms)
{
	if (!spath.empty() && ms % 100 == 0) load();
	for (; iact < acts.size() && acts[iact].ms <= ms; iact++) {
		const act& a = acts[iact];
		if (a.verb == "rxwin") {
			vt_net_rx_window(atoi(a.arg.c_str()));
			fprintf(lg, "%10.3f P: rx-window %s\n", ms_of(now_us), a.arg.c_str());
			continue;
		}
		link& l = find(a.link);
		if (a.verb == "close") l.shut = true;
		else if (a.verb == "text") l.out += unesc(a.arg);
		else if (a.verb == "burst") {
			int n = atoi(a.arg.c_str());
			for (int k = 0; k < n; k += 64) {
				char b[80];
				snprintf(b, sizeof b, "%-10s %04d ", a.link.c_str(), k / 64);
				std::string s = b;
				while (s.size() < 62) s += char('a' + s.size() % 26);
				s += "\r\n";
				l.out += s.substr(0, n - k < 64 ? n - k : 64);
			}
		}
		fprintf(lg, "%10.3f P> %s %s %s\n", ms_of(now_us), a.link.c_str(), a.verb.c_str(), vis(unesc(a.arg)).c_str());
	}
	for (auto& l : links) {
		std::string path = dir + "/" + l.name;
		if (l.shut && l.fd >= 0 && l.out.empty()) {
			fprintf(lg, "%10.3f P: %s closed by the script\n", ms_of(now_us), l.name.c_str());
			close(l.fd);
			l.fd = -1;
		}
		if (l.shut) continue;
		if (l.fd < 0) {
			struct stat st;
			if (lstat(path.c_str(), &st)) continue;
			l.fd = open(path.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
			if (l.fd < 0) continue;
			fprintf(lg, "%10.3f P: %s opened\n", ms_of(now_us), l.name.c_str());
		}
		char b[4096];
		ssize_t r;
		while ((r = read(l.fd, b, sizeof b)) > 0) {
			l.nin += r;
			fprintf(lg, "%10.3f P< %s %zd \"%s\"\n", ms_of(now_us), l.name.c_str(), r, vis(std::string(b, r)).c_str());
		}
		if (r == 0 || (r < 0 && errno != EAGAIN && errno != EINTR)) {
			fprintf(lg, "%10.3f P: %s closed (%s)\n", ms_of(now_us), l.name.c_str(), r ? strerror(errno) : "EOF");
			close(l.fd);
			l.fd = -1;
			continue;
		}
		if (!l.out.empty()) {
			ssize_t w = write(l.fd, l.out.data(), l.out.size());
			if (w > 0) { l.out.erase(0, w); l.nout += w; }
		}
	}
}

}  // namespace

void nd_init(const char* script, const char* log)
{
	if (log && *log) {
		lg = fopen(log, "w");
		if (!lg) { perror(log); exit(1); }
		setvbuf(lg, nullptr, _IOLBF, 0);
		dir = std::string(log) + ".pty";
	} else dir = "netd.pty";
	mkdir(dir.c_str(), 0755);
	vt_net_config(nullptr, -1, dir.c_str());
	vt_net_ssu(1);
	vt_net_set_log(netd_log);
	// the plain line and the sessions of comm1 are always watched
	for (const char* n : {"comm1", "comm1.s1", "comm1.s2", "comm1.s3", "comm1.s4"}) find(n);
	if (script && *script) {
		spath = script;
		if (access(script, R_OK)) { perror(script); exit(1); }
		load();
	}
	fprintf(lg, "netd_host: %zu actions, ptys in %s\n", acts.size(), dir.c_str());
}

void nd_service(volatile uint64_t* w, uint64_t us)
{
	now_us = us;
	uint64_t ms = us / 1000;
	if (ms == last_ms) return;
	last_ms = ms;
	vt_net_service(w, ms);
	peer(ms);
}

void nd_line(int d, uint8_t b, uint64_t us)
{
	(d ? d_h : d_t).byte(b, us);
}

void nd_note(uint64_t us, const char* what)
{
	fprintf(lg, "%10.3f note: %s\n", ms_of(us), what);
}

void nd_final()
{
	d_t.flush();
	d_h.flush();
	for (auto& l : links)
		fprintf(lg, "netd_host: %s read %llu, wrote %llu, %zu unwritten\n", l.name.c_str(),
			(unsigned long long)l.nin, (unsigned long long)l.nout, l.out.size());
	fflush(lg);
}
