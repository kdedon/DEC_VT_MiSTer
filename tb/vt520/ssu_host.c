/*
 * Scripted TD/SMP (SSU) host for the benches: answers the terminal's
 * session management commands the way a VT420 host does, sends timed
 * commands and data from a script, and logs every byte and message.
 * Written from the protocol description (docs/vt-net-protocol.md, TD/SMP).
 *
 *   ssu_open(script, log)   once, before any other call
 *   ssu_rx(c, us)           a byte the terminal sent, at time us
 *   ssu_tx(us)              the next byte for the terminal, or -1
 *
 * Script: one action per line, "<ms> <verb> [args]"; '#' starts a comment.
 * Text arguments take C escapes (\r \n \xNN \\).
 *   <ms> raw <text>         bytes as they are
 *   <ms> cmd <text>         DC4 <text> FS (params as wire characters)
 *   <ms> data <id> <text>   SELECT <id> if it is not the host's selected
 *                           session, then the text with DC1/DC3/DC4 escaped
 *   <ms> credits <id> <n>   ADD_CREDITS
 *   <ms> mute <op> [n]      do not answer the next n (default 1) <op> commands
 *   <ms> set <key> <value>  probe (reply to PROBE, e.g. AAD; "echo" = A + the
 *                           terminal's variant and maximum), grant (credits
 *                           given after OPEN and VERIFY), topup (grant again
 *                           when the terminal's balance falls below it)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif
void ssu_open(const char *script, const char *log);
void ssu_rx(int c, long long us);
int ssu_tx(long long us);
void ssu_dtr(int on, long long us);
void ssu_final(void);
#ifdef __cplusplus
}
#endif

#define DC1 0x11
#define DC3 0x13
#define DC4 0x14
#define FS 0x1C
#define US 0x1F
#define NACT 512
#define QN 65536

struct act { long long us; char verb[12]; char arg[512]; };
static struct act acts[NACT];
static int nact, iact;
static FILE *lg;
static unsigned char q[QN];
static unsigned qh, qt;
static char probe[8] = "echo";
static long grant = 256, topup = 64;
static int mute_op, mute_n;
static int host_sel;             /* session the host's data goes to */
static int term_sel;             /* session the terminal's data comes from */
static long term_cred[64];       /* credits the terminal gave the host */
static long host_cred[64];       /* credits the host gave the terminal */
static long rx_data[64];
/* terminal -> host parser */
static int in_cmd, in_esc;
static unsigned char cb[600];      /* vis() needs 4 x this */
static int cn;
static long long cmd_us;
/* data runs logged as one line */
static char drun[256];
static int dn, dsid;
static long long d_us, d_last;

static long long now_us;
static FILE *bl;                 /* every byte: time, direction, hex */

static double ms_of(long long us) { return us / 1000.0; }

static void vis(char *o, const unsigned char *s, int n)
{
	int i;
	*o = 0;
	for (i = 0; i < n; i++) {
		unsigned c = s[i];
		if (c == DC4) strcat(o, "DC4 ");
		else if (c == FS) strcat(o, " FS");
		else if (c == US) strcat(o, "<US>");
		else if (c >= 0x20 && c < 0x7F) { size_t l = strlen(o); o[l] = (char)c; o[l + 1] = 0; }
		else sprintf(o + strlen(o), "<%02X>", c);
	}
}

static void flush_data(void)
{
	char v[2600];
	if (!dn)
		return;
	vis(v, (unsigned char *)drun, dn);
	fprintf(lg, "%10.3f T> data s%d %d \"%s\"\n", ms_of(d_us), dsid, dn, v);
	dn = 0;
}

static void put(unsigned char c) { q[qt++ % QN] = c; }

static void put_cmd(const char *body, int n)
{
	char v[2600];
	int i;
	put(DC4);
	for (i = 0; i < n; i++)
		put((unsigned char)body[i]);
	put(FS);
	vis(v, (const unsigned char *)body, n);
	fprintf(lg, "%10.3f H< DC4 %s FS\n", ms_of(now_us), v);
}

static void report(int op, int p, int r)
{
	char b[4] = { '=', (char)op, (char)p, (char)r };
	put_cmd(b, 4);
}

static void add_credits(int id, long n)
{
	char b[5];
	int k = 0;
	b[k++] = '+';
	b[k++] = (char)(0x40 + id);
	if (n >= 1024)
		b[k++] = (char)(0x20 + ((n >> 10) & 0x1F));
	b[k++] = (char)(0x20 + ((n >> 5) & 0x1F));
	b[k++] = (char)(0x40 + (n & 0x1F) + ((n >> 10) & 0x20));
	host_cred[id] += n;
	put_cmd(b, k);
	fprintf(lg, "%10s    ADD_CREDITS s%d +%ld (terminal now has %ld)\n", "", id, n, host_cred[id]);
}

static long dec_credits(const unsigned char *p, int n)
{
	long v = 0;
	int i;
	for (i = 0; i < n - 1; i++)
		v = (v << 5) | (p[i] & 0x1F);
	if (n > 0)
		v = (v << 5) | (p[n - 1] & 0x1F) | ((p[n - 1] & 0x20) ? 0x8000 : 0);
	return v;
}

static const char *opname(int op)
{
	switch (op) {
	case '!': return "PROBE";
	case '"': return "OPEN_SESSION";
	case '#': return "SELECT_SESSION";
	case '*': return "RESET";
	case '+': return "ADD_CREDITS";
	case '-': return "VERIFY_CREDITS";
	case '.': return "CLOSE_SESSION";
	case '/': return "DISABLE";
	case '0': return "ZERO_CREDITS";
	case ':': return "SEND_BREAK";
	case ';': return "REQUEST_RESTORE";
	case '<': return "RESTORE_START";
	case '=': return "REPORT";
	case '>': return "RESTORE_END";
	case '?': return "QUERY_SESSION";
	}
	return "UNKNOWN";
}

static void got_cmd(void)
{
	char v[2600];
	int op = cn ? cb[0] : 0, id = cn > 1 ? cb[1] - 0x40 : 0;
	vis(v, cb, cn);
	fprintf(lg, "%10.3f T> DC4 %s FS  %s", ms_of(cmd_us), v, opname(op));
	if (op == '+')
		fprintf(lg, " s%d +%ld", id, dec_credits(cb + 2, cn - 2));
	fprintf(lg, "\n");
	if (op == '+' && id >= 0 && id < 64) {
		term_cred[id] += dec_credits(cb + 2, cn - 2);
		return;
	}
	if (op == '#' && id >= 0 && id < 64)
		term_sel = id;
	if (op == '0' && id >= 0 && id < 64)
		term_cred[id] = 0;
	if (op == '=' || op == '+' || op == ':')
		return;
	if (mute_n && op == mute_op) {
		mute_n--;
		fprintf(lg, "%10s    (muted)\n", "");
		return;
	}
	switch (op) {
	case '!':
		if (cn >= 4 && cb[1] == '@') {
			char b[4] = { '!', 'A', (char)cb[2], (char)cb[3] };
			if (strcmp(probe, "echo"))
				memcpy(b + 1, probe, 3);
			put_cmd(b, 4);
		} else
			report('!', 'a', '@');
		break;
	case '"':
		report('"', cb[1], '@');
		if (id >= 0 && id < 64) {
			host_cred[id] = 0;
			term_cred[id] = 0;
			if (grant)
				add_credits(id, grant);
		}
		break;
	case '#': case '*': case '.': case '0': case '?':
		report(op, cb[1], '@');
		if (op == '*' && id >= 0 && id < 64)
			host_cred[id] = 0;
		break;
	case '-':
		report(op, cb[1], '@');
		if (id >= 0 && id < 64) {
			host_cred[id] = 0;
			if (grant)
				add_credits(id, grant);
		}
		break;
	case '/': case ';': case '<': case '>':
		report(op, 'a', '@');
		break;
	default:
		fprintf(lg, "%10s    (no answer)\n", "");
	}
}

static void unesc(char *s)
{
	char *o = s;
	while (*s) {
		if (*s == '\\' && s[1]) {
			s++;
			if (*s == 'r') *o++ = '\r';
			else if (*s == 'n') *o++ = '\n';
			else if (*s == 'e') *o++ = 0x1B;
			else if (*s == 'x') { *o++ = (char)strtol(s + 1, &s, 16); continue; }
			else *o++ = *s;
			s++;
		} else
			*o++ = *s++;
	}
	*o = 0;
}

void ssu_open(const char *script, const char *log)
{
	FILE *f = fopen(script, "r");
	char line[640];
	lg = log && *log ? fopen(log, "w") : stdout;
	if (!lg)
		lg = stdout;
	if (log && *log) {
		char b[600];
		snprintf(b, sizeof b, "%s.bytes", log);
		bl = fopen(b, "w");
	}
	if (!f) {
		fprintf(stderr, "ssu: no script %s\n", script);
		return;
	}
	while (fgets(line, sizeof line, f) && nact < NACT) {
		double ms;
		int k = 0;
		char *p;
		if ((p = strchr(line, '\n')) != NULL) *p = 0;
		if (line[0] == '#' || sscanf(line, "%lf %11s %n", &ms, acts[nact].verb, &k) < 2)
			continue;
		acts[nact].us = (long long)(ms * 1000);
		strncpy(acts[nact].arg, line + k, sizeof acts[nact].arg - 1);
		unesc(acts[nact].arg);
		nact++;
	}
	fclose(f);
	fprintf(lg, "# ms         dir message (T> terminal to host, H< host to terminal)\n");
}

static void run_act(struct act *a)
{
	char v[2600];
	const char *s = a->arg;
	int id;
	fprintf(lg, "%10.3f -- %s %s\n", ms_of(a->us), a->verb, (vis(v, (const unsigned char *)s, (int)strlen(s)), v));
	if (!strcmp(a->verb, "raw")) {
		while (*s) put((unsigned char)*s++);
	} else if (!strcmp(a->verb, "cmd")) {
		put_cmd(s, (int)strlen(s));
	} else if (!strcmp(a->verb, "data")) {
		id = atoi(s);
		s = strchr(s, ' ') ? strchr(s, ' ') + 1 : "";
		if (id != host_sel) {
			char b[2] = { '#', (char)(0x40 + id) };
			put_cmd(b, 2);
			host_sel = id;
		}
		if ((long)strlen(s) > term_cred[id])
			fprintf(lg, "%10s    note: %d bytes, terminal granted %ld\n", "", (int)strlen(s), term_cred[id]);
		for (; *s; s++) {
			unsigned char c = (unsigned char)*s;
			if (c == DC1 || c == DC3 || c == DC4) { put(DC4); put(c == DC1 ? 'Q' : c == DC3 ? 'S' : 'T'); }
			else put(c);
			term_cred[id]--;
		}
	} else if (!strcmp(a->verb, "credits")) {
		long n = 0;
		sscanf(s, "%d %ld", &id, &n);
		add_credits(id, n);
	} else if (!strcmp(a->verb, "mute")) {
		mute_op = s[0];
		mute_n = s[1] ? atoi(s + 1) : 1;
		if (mute_n < 1) mute_n = 1;
	} else if (!strcmp(a->verb, "set")) {
		char k[16] = "", val[16] = "";
		sscanf(s, "%15s %15s", k, val);
		if (!strcmp(k, "probe")) { strncpy(probe, val, 7); }
		else if (!strcmp(k, "grant")) grant = atol(val);
		else if (!strcmp(k, "topup")) topup = atol(val);
	}
}

void ssu_rx(int c, long long us)
{
	now_us = us;
	if (bl)
		fprintf(bl, "%10.3f T %02X\n", ms_of(us), c);
	if (in_cmd) {
		if (c == FS) {
			in_cmd = 0;
			got_cmd();
		} else if (c == DC4) {
			char v[2600];
			vis(v, cb, cn);
			fprintf(lg, "%10.3f T> (DC4 %s cut by DC4)\n", ms_of(us), v);
			cn = 0;
			cmd_us = us;
		} else if (cn < (int)sizeof cb)
			cb[cn++] = (unsigned char)c;
		return;
	}
	if (in_esc) {
		in_esc = 0;
		if (c == 'Q' || c == 'S' || c == 'T')
			c = c == 'Q' ? DC1 : c == 'S' ? DC3 : DC4;
		else {
			/* DC4 + opcode: a command */
			flush_data();
			in_cmd = 1;
			cn = 0;
			cb[cn++] = (unsigned char)c;
			return;
		}
	} else if (c == DC4) {
		in_esc = 1;
		cmd_us = us;
		return;
	} else if (c == DC1 || c == DC3) {
		flush_data();
		fprintf(lg, "%10.3f T> %s (link)\n", ms_of(us), c == DC1 ? "XON" : "XOFF");
		return;
	}
	if (dn && (dsid != term_sel || dn >= (int)sizeof drun))
		flush_data();
	if (!dn) { d_us = us; dsid = term_sel; }
	drun[dn++] = (char)c;
	d_last = us;
	if (term_sel > 0 && term_sel < 64) {
		rx_data[term_sel]++;
		if (--host_cred[term_sel] < topup && grant) {
			flush_data();
			add_credits(term_sel, grant);
		}
	}
}

int ssu_tx(long long us)
{
	now_us = us;
	if (dn && us - d_last > 20000)
		flush_data();
	while (iact < nact && acts[iact].us <= us) {
		flush_data();
		run_act(&acts[iact++]);
	}
	fflush(lg);
	if (bl)
		fflush(bl);
	if (qh == qt)
		return -1;
	if (bl)
		fprintf(bl, "%10.3f H %02X\n", ms_of(us), q[qh % QN]);
	return q[qh++ % QN];
}

void ssu_dtr(int on, long long us) { (void)on; (void)us; }

void ssu_final(void)
{
	flush_data();
	if (lg)
		fflush(lg);
}
