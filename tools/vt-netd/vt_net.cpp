// MiSTer serial bridge: ring service, Hayes modem, telnet, TLS, answer and
// raw ports. The ring layout is in docs/vt-net-protocol.md.

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <errno.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <dlfcn.h>
#include <pthread.h>
#include <signal.h>
#include <netdb.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>

#include "vt_net.h"
#include "vt_ssu.h"

static void log_stdout(const char *fmt, va_list ap)
{
	fputs("vt_net: ", stdout);
	vprintf(fmt, ap);
	fflush(stdout);
}

static void (*log_fn)(const char *, va_list) = log_stdout;

void vt_net_set_log(void (*fn)(const char *fmt, va_list ap))
{
	log_fn = fn ? fn : log_stdout;
}

static void vlog(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void vlog(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	log_fn(fmt, ap);
	va_end(ap);
}

static char *trim(char *s)
{
	while (isspace((unsigned char)*s)) s++;
	char *e = s + strlen(s);
	while (e > s && isspace((unsigned char)e[-1])) *--e = 0;
	return s;
}

// A dial target: [raw://]host[:port][,raw][,noverify]
struct target { char host[128]; int port, tls, raw, verify; };

static int parse_target(const char *in, target *t, int tls)
{
	char buf[160];
	snprintf(buf, sizeof buf, "%s", in);
	memset(t, 0, sizeof *t);
	t->tls = tls;
	t->verify = 1;
	char *opt = strchr(buf, ',');
	if (opt) *opt++ = 0;
	while (opt)
	{
		char *nx = strchr(opt, ',');
		if (nx) *nx++ = 0;
		opt = trim(opt);
		if (!strcasecmp(opt, "raw")) t->raw = 1;
		else if (!strcasecmp(opt, "noverify")) t->verify = 0;
		else return -1;
		opt = nx;
	}
	char *s = trim(buf);
	if (!strncasecmp(s, "raw://", 6)) { t->raw = 1; s += 6; }

	char *port = NULL;
	if (*s == '[')
	{
		char *e = strchr(s, ']');
		if (!e) return -1;
		*e = 0;
		s++;
		if (e[1] == ':') port = e + 2;
	}
	else
	{
		char *c = strchr(s, ':');
		if (c && !strchr(c + 1, ':')) { *c = 0; port = c + 1; }
	}
	for (char *p = s; *p; p++)
		if (isspace((unsigned char)*p)) return -1;
	if (!*s || strlen(s) >= sizeof t->host) return -1;
	snprintf(t->host, sizeof t->host, "%s", s);
	t->port = t->tls ? 992 : 23;
	if (port)
	{
		char *e;
		long v = strtol(port, &e, 10);
		if (*e || v <= 0 || v > 65535) return -1;
		t->port = (int)v;
	}
	return 0;
}

// An ssh target: [user@]host[:port], IPv6 as [addr]:port; port 0 leaves
// it to ssh. Names that ssh could take for options are refused.
static int parse_ssh(const char *in, char *user, size_t ul, char *host, size_t hl, int *port)
{
	char buf[160];
	snprintf(buf, sizeof buf, "%s", in);
	char *s = trim(buf);
	user[0] = 0;
	*port = 0;
	char *at = strchr(s, '@');
	if (at)
	{
		*at = 0;
		if (!*s || *s == '-' || strlen(s) >= ul) return -1;
		for (char *c = s; *c; c++)
			if (!isalnum((unsigned char)*c) && *c != '.' && *c != '_' && *c != '-') return -1;
		snprintf(user, ul, "%s", s);
		s = at + 1;
	}
	char *pp = NULL;
	int v6 = *s == '[';
	if (v6)
	{
		char *e = strchr(s, ']');
		if (!e || (e[1] && e[1] != ':')) return -1;
		*e = 0;
		s++;
		if (e[1]) pp = e + 2;
	}
	else if ((pp = strchr(s, ':'))) *pp++ = 0;
	if (!*s || *s == '-' || strlen(s) >= hl) return -1;
	for (char *c = s; *c; c++)
		if (!isalnum((unsigned char)*c) && *c != '.' && *c != '_' && *c != '-' && !(v6 && (*c == ':' || *c == '%')))
			return -1;
	snprintf(host, hl, "%s", s);
	if (pp)
	{
		char *e;
		long v = strtol(pp, &e, 10);
		if (!*pp || *e || v <= 0 || v > 65535) return -1;
		*port = (int)v;
	}
	return 0;
}

// ---- OpenSSL, loaded at run time ----

typedef void SSL;
typedef void SSL_CTX;
static struct
{
	int state; // 0 untried, 1 loaded, -1 missing
	int (*init_ssl)(uint64_t, const void *);
	const void *(*client_method)(void);
	SSL_CTX *(*ctx_new)(const void *);
	void (*ctx_free)(SSL_CTX *);
	long (*ctx_ctrl)(SSL_CTX *, int, long, void *);
	void (*ctx_set_verify)(SSL_CTX *, int, void *);
	int (*ctx_load_verify)(SSL_CTX *, const char *, const char *);
	int (*ctx_default_paths)(SSL_CTX *);
	const char *(*default_file)(void);
	SSL *(*ssl_new)(SSL_CTX *);
	void (*ssl_free)(SSL *);
	int (*set_fd)(SSL *, int);
	long (*ssl_ctrl)(SSL *, int, long, void *);
	int (*set1_host)(SSL *, const char *);
	void *(*get0_param)(SSL *);
	int (*param_set1_ip_asc)(void *, const char *);
	int (*connect)(SSL *);
	int (*read)(SSL *, void *, int);
	int (*write)(SSL *, const void *, int);
	int (*get_error)(const SSL *, int);
	long (*verify_result)(const SSL *);
	int (*shutdown)(SSL *);
	const char *(*verify_str)(long);
	unsigned long (*err_get)(void);
	void (*err_str)(unsigned long, char *, size_t);
	void (*err_clear)(void);
	SSL_CTX *ctx[2]; // [verify]
	int have_ca;
} ossl;

static int tls_load(void)
{
	if (ossl.state) return ossl.state > 0;
	ossl.state = -1;
	static const char *names[] = { "libssl.so.1.1", "libssl.so.3", "libssl.so" };
	void *h = NULL;
	for (unsigned i = 0; i < sizeof names / sizeof names[0] && !h; i++) h = dlopen(names[i], RTLD_NOW | RTLD_GLOBAL);
	if (!h) { vlog("no libssl\n"); return 0; }
#define SYM(f, n) if (!(*(void **)&ossl.f = dlsym(h, n))) { vlog("libssl lacks %s\n", n); return 0; }
	SYM(init_ssl, "OPENSSL_init_ssl");
	SYM(client_method, "TLS_client_method");
	SYM(ctx_new, "SSL_CTX_new");
	SYM(ctx_free, "SSL_CTX_free");
	SYM(ctx_ctrl, "SSL_CTX_ctrl");
	SYM(ctx_set_verify, "SSL_CTX_set_verify");
	SYM(ctx_load_verify, "SSL_CTX_load_verify_locations");
	SYM(ctx_default_paths, "SSL_CTX_set_default_verify_paths");
	SYM(default_file, "X509_get_default_cert_file");
	SYM(ssl_new, "SSL_new");
	SYM(ssl_free, "SSL_free");
	SYM(set_fd, "SSL_set_fd");
	SYM(ssl_ctrl, "SSL_ctrl");
	SYM(set1_host, "SSL_set1_host");
	SYM(get0_param, "SSL_get0_param");
	SYM(param_set1_ip_asc, "X509_VERIFY_PARAM_set1_ip_asc");
	SYM(connect, "SSL_connect");
	SYM(read, "SSL_read");
	SYM(write, "SSL_write");
	SYM(get_error, "SSL_get_error");
	SYM(verify_result, "SSL_get_verify_result");
	SYM(shutdown, "SSL_shutdown");
	SYM(verify_str, "X509_verify_cert_error_string");
	SYM(err_get, "ERR_get_error");
	SYM(err_str, "ERR_error_string_n");
	SYM(err_clear, "ERR_clear_error");
#undef SYM
	ossl.init_ssl(0, NULL);
	// SSL_write uses write(); a peer that has gone must not kill the process
	signal(SIGPIPE, SIG_IGN);
	ossl.state = 1;
	return 1;
}

// CA bundles already on the system; nothing is installed for this.
static const char *ca_files[] = { "/usr/lib/python3.9/site-packages/certifi/cacert.pem", NULL, NULL };
static int ca_defaults = 1;

void vt_net_ca_file(const char *path)
{
	ca_files[0] = path;
	ca_defaults = 0;
	for (int i = 0; i < 2; i++)
		if (ossl.ctx[i]) { ossl.ctx_free(ossl.ctx[i]); ossl.ctx[i] = NULL; }
}

static SSL_CTX *tls_ctx(int verify)
{
	if (!tls_load()) return NULL;
	SSL_CTX *&c = ossl.ctx[verify ? 1 : 0];
	if (c) return c;
	c = ossl.ctx_new(ossl.client_method());
	if (!c) return NULL;
	ossl.ctx_ctrl(c, 33 /* SSL_CTRL_MODE */, 1 | 2 /* partial write, moving buffer */, NULL);
	ossl.ctx_set_verify(c, verify ? 1 /* SSL_VERIFY_PEER */ : 0, NULL);
	if (verify)
	{
		ossl.have_ca = 0;
		if (ca_defaults)
		{
			ca_files[1] = ossl.default_file();
			ossl.ctx_default_paths(c);
		}
		for (int i = 0; ca_files[i]; i++)
			if (!access(ca_files[i], R_OK) && ossl.ctx_load_verify(c, ca_files[i], NULL) == 1) ossl.have_ca = 1;
		if (!ossl.have_ca) vlog("no CA bundle found\n");
	}
	return c;
}

// ---- name lookup in a thread ----

struct dns_job
{
	char host[128], port[8];
	struct addrinfo *res;
	int err, done, refs;
};

static void dns_release(dns_job *j)
{
	if (__atomic_sub_fetch(&j->refs, 1, __ATOMIC_ACQ_REL)) return;
	if (j->res) freeaddrinfo(j->res);
	free(j);
}

static void *dns_thread(void *arg)
{
	dns_job *j = (dns_job *)arg;
	struct addrinfo hints;
	memset(&hints, 0, sizeof hints);
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	j->err = getaddrinfo(j->host, j->port, &hints, &j->res);
	__atomic_store_n(&j->done, 1, __ATOMIC_RELEASE);
	dns_release(j);
	return NULL;
}

static dns_job *dns_start(const char *host, int port)
{
	dns_job *j = (dns_job *)calloc(1, sizeof *j);
	if (!j) return NULL;
	snprintf(j->host, sizeof j->host, "%s", host);
	snprintf(j->port, sizeof j->port, "%d", port);
	j->refs = 2;
	pthread_t t;
	pthread_attr_t a;
	pthread_attr_init(&a);
	pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
	pthread_attr_setstacksize(&a, 128 * 1024);
	int r = pthread_create(&t, &a, dns_thread, j);
	pthread_attr_destroy(&a);
	if (r) { free(j); return NULL; }
	return j;
}

// ---- ports ----

enum { T_OFF, T_CMD, T_DNS, T_TCP, T_TLS, T_ONLINE, T_ESCAPED, T_LISTEN, T_RING, T_RAW };
enum { TN_DATA, TN_IAC, TN_OPT, TN_SB, TN_SB_IAC, TN_CR };
enum { IAC = 255, DONT = 254, DO = 253, WONT = 252, WILL = 251, SB = 250, BRK = 243, SE = 240 };
enum { O_BINARY = 0, O_ECHO = 1, O_SGA = 3, O_TTYPE = 24, O_NAWS = 31 };

#define NETQ 8192
#define COREQ 4096
#define PTYQ 4096
#define RING_MS 2000     // RING cadence
#define RI_MS 1000       // RI high at the start of each ring
#define RETRY_MS 5000    // listener or pty that failed
#define DC1 0x11
#define DC3 0x13
#define DSR_MS 3000      // wait for the answer to DSR 85
#define DSR_GAP 2000     // fewest ms between two DSR 85
#define HOLD_MS 200      // a held DC4 or ESC goes out as data after this
#define SSU_UP_MS 5000   // SSU mode without an answer ends after this

// One connection: the line itself, or a session on it.
struct chan
{
	int st, mode, raw_tcp;
	char label[48];
	int cols, rows, noscr;
	// modem settings
	int echo, verbose, quiet, amp_d, amp_c, amp_k, s0, s2, s7, s12;
	char line[160], last[160];
	int llen;
	// escape detection
	uint64_t last_tx, last_plus;
	int plus;
	// incoming call in dial-out mode
	int rings;
	uint64_t ring_t;
	// connection (dialled or accepted)
	target tg;
	dns_job *dns;
	struct addrinfo *ai, *ai_cur;
	int fd, inbound;
	short frev;
	SSL *ssl;
	uint64_t deadline;
	char err[96];
	// listener
	int lfd, lport, lfail;
	short lrev;
	uint64_t lretry;
	// pty
	int pfd, slave, pfail;
	int pstop;               // slave stopped by us: 1 VSTOP, 2 TCOOFF
	short prev;
	char plabel[48], pts[64], link[200];
	uint64_t pretry;
	uint8_t ptyq[PTYQ];
	int ptyq_len;
	// telnet
	int telnet, server, ts, tcmd;
	uint8_t us[256], us_req[256], him[256], him_req[256];
	uint8_t sb[64];
	int sblen, sb_over;
	int naws_c, naws_r, noscr_tn;
	int ws_c, ws_r;          // pty window size last set
	char peer_tt[8];
	int peer_c, peer_r;
	// queues
	uint8_t netq[NETQ];
	int netq_len;
	uint8_t coreq[COREQ];
	int coreq_len;
	uint8_t brk_in;
	uint32_t ev_seq;
	int ev_rc;
	// TD/SMP session: service kind, child of an exec service
	int svc;
	const char *cmd;
	pid_t pid;
	uint64_t exit_t;         // peer gone: close once its output is out
	// ssh dial: fd is the master of the pty ssh runs on, pid ssh
	int ssh;
	uint64_t ssh_end;        // ssh exited at
};

// One core serial line: ring state and its connection.
struct port
{
	chan c;
	// ring state
	uint32_t tx_rd, rx_wr;
	// the line's XON/XOFF: fc while DC1/DC3 from the core are flow control,
	// xoff while the core has stopped RX
	int fc, xoff, ixany;
	uint8_t c_stop, c_start;
	uint32_t rate_rd;        // RX taken by the core since rate_t
	uint64_t rate_t;
	int win;                 // the RX window under XON/XOFF
	int dtr;
	uint8_t brk_out_seen;
	uint64_t last5, last10, last11, last12, last13;
	int sg_c[SSU_MAX + 1], sg_r[SSU_MAX + 1];   // per session geometry, 0 = the line's
	// TD/SMP: while eng is set the line carries sessions, each its own chan
	ssu *eng;
	chan *ss[SSU_MAX + 1];
	int ssu_live;            // the engine's link has been up or probing
	uint64_t ssu_t;          // SSU mode entered at
	uint64_t dis_t;          // DISABLE sent at: its REPORT is dropped
	int ndis;
	// detection on a plain raw line
	uint8_t hold[16];        // bytes that may start a PROBE or a DSR reply
	int nhold;
	uint64_t hold_t;
	int t_xoff;              // the terminal's last DC1/DC3 was DC3
	int dsr_want;            // ask the terminal for its session status
	uint64_t dsr_t;          // asked at (0: no answer awaited)
	uint64_t dsr_last;
};

static port ports[VTN_MAXPORTS];
static int active, cur_epoch = -1, cur_n, inited;
static uint32_t cur_s;
static uint32_t beat;
static char model[9];
static char bind_addr[64] = "0.0.0.0";
static int port_base = 2300;
static char pty_dir[128] = "/run/mister-serial";
static int rx_window;     // 0: from the line's rate
static int ssu_auto;
static char ssu_off[8][16];
static int ssu_noff;
static uint64_t svc_now;

// Session services: what a session name opens.
enum { SV_PTY, SV_MODEM, SV_EXEC, SV_DIAL };
struct service { char name[SSU_NAME + 1]; int kind, tls; char arg[160]; };
static service services[16];
static int nservices;
static char ssh_path[128] = "ssh";
static char ssh_term[32] = "vt220";   // "model": the model's name
#define REAP 32
#define KILL_MS 2000     // SIGKILL a child that outlives SIGHUP by this
static struct { pid_t pid; uint64_t t; } reap[REAP];

// Children told to go (SIGHUP) are reaped here, killed if they linger.
static void reap_add(pid_t pid)
{
	for (int k = 0; k < REAP; k++)
		if (!reap[k].pid) { reap[k].pid = pid; reap[k].t = svc_now; return; }
	kill(pid, SIGKILL);
	waitpid(pid, NULL, 0);
}

static void reap_poll(void)
{
	for (int k = 0; k < REAP; k++)
	{
		if (!reap[k].pid) continue;
		if (waitpid(reap[k].pid, NULL, WNOHANG) != 0) reap[k].pid = 0;
		else if (svc_now - reap[k].t >= KILL_MS) kill(reap[k].pid, SIGKILL);
	}
}

void vt_net_config(const char *bind, int base, const char *dir)
{
	if (bind) snprintf(bind_addr, sizeof bind_addr, "%s", bind);
	if (base >= 0) port_base = base;
	if (dir) snprintf(pty_dir, sizeof pty_dir, "%s", dir);
}

void vt_net_ssh(const char *path)
{
	snprintf(ssh_path, sizeof ssh_path, "%s", path);
}

int vt_net_ssh_term(const char *name)
{
	if (!*name || strlen(name) >= sizeof ssh_term) return -1;
	for (const char *c = name; *c; c++)
		if (!isalnum((unsigned char)*c) && !strchr("._+-", *c)) return -1;
	snprintf(ssh_term, sizeof ssh_term, "%s", name);
	return 0;
}

void vt_net_rx_window(int n)
{
	rx_window = n <= 0 ? 0 : n < 16 ? 16 : n > 4096 ? 4096 : n;
}

void vt_net_ssu(int on)
{
	ssu_auto = !!on;
}

int vt_net_ssu_off(const char *label)
{
	if (ssu_noff == (int)(sizeof ssu_off / sizeof ssu_off[0])) return -1;
	snprintf(ssu_off[ssu_noff++], sizeof ssu_off[0], "%s", label);
	return 0;
}

int vt_net_ssu_service(const char *spec)
{
	const char *eq = strchr(spec, '=');
	if (!eq || eq == spec || eq - spec > SSU_NAME || !eq[1] || nservices == (int)(sizeof services / sizeof services[0]))
		return -1;
	service v;
	memset(&v, 0, sizeof v);
	snprintf(v.name, sizeof v.name, "%.*s", (int)(eq - spec), spec);
	const char *t = eq + 1;
	if (!strcmp(t, "pty")) v.kind = SV_PTY;
	else if (!strcmp(t, "modem")) v.kind = SV_MODEM;
	else if (!strncmp(t, "exec:", 5))
	{
		v.kind = SV_EXEC;
		t += 5;
		if (!*t) return -1;
	}
	else if (!strncasecmp(t, "ssh:", 4))
	{
		v.kind = SV_DIAL;
		char u[33], h[128];
		int pn;
		if (parse_ssh(t + 4, u, sizeof u, h, sizeof h, &pn) < 0) return -1;
	}
	else
	{
		v.kind = SV_DIAL;
		if (!strncasecmp(t, "tls:", 4)) { v.tls = 1; t += 4; }
		else if (!strncasecmp(t, "telnet:", 7)) t += 7;
		target tg;
		if (parse_target(t, &tg, v.tls) < 0) return -1;
	}
	if (strlen(t) >= sizeof v.arg) return -1;
	snprintf(v.arg, sizeof v.arg, "%s", t);
	services[nservices++] = v;
	return 0;
}

static void core_put(chan *p, const void *d, int n)
{
	if (n > COREQ - p->coreq_len) n = COREQ - p->coreq_len;
	memcpy(p->coreq + p->coreq_len, d, n);
	p->coreq_len += n;
}

static void core_puts(chan *p, const char *s) { core_put(p, s, strlen(s)); }

static void net_put(chan *p, const void *d, int n)
{
	if (n > NETQ - p->netq_len) n = NETQ - p->netq_len;
	memcpy(p->netq + p->netq_len, d, n);
	p->netq_len += n;
}

// Result codes reach the guest only in dial-out mode; the state word
// always shows them.
static void result(chan *p, int rc)
{
	static const char *txt[] = { "OK", "CONNECT", "RING", "NO CARRIER", "ERROR" };
	p->ev_rc = rc;
	p->ev_seq++;
	if (p->mode != VTN_M_DIAL || p->quiet) return;
	char b[32];
	if (p->verbose) snprintf(b, sizeof b, "\r\n%s\r\n", txt[rc]);
	else snprintf(b, sizeof b, "%d\r", rc);
	core_puts(p, b);
}

static void modem_defaults(chan *p)
{
	p->echo = 1;
	p->quiet = 0;
	p->verbose = 1;
	p->amp_d = 2;
	p->amp_c = 1;
	p->amp_k = 4;
	p->s0 = 0;
	p->s2 = '+';
	p->s7 = 30;
	p->s12 = 50;
}

static void set_state(chan *p, int st)
{
	if (p->st != st) p->ev_seq++;
	p->st = st;
}

static int idle_state(chan *p)
{
	static const int st[] = { T_OFF, T_CMD, T_LISTEN, T_RAW };
	return st[p->mode & 3];
}

static void conn_close(chan *p)
{
	if (p->dns) { dns_release(p->dns); p->dns = NULL; }
	if (p->ai) { freeaddrinfo(p->ai); p->ai = p->ai_cur = NULL; }
	if (p->ssl)
	{
		ossl.shutdown(p->ssl);
		ossl.ssl_free(p->ssl);
		p->ssl = NULL;
	}
	if (p->ssh && p->pid > 0)
	{
		kill(p->pid, SIGHUP);
		reap_add(p->pid);
		p->pid = 0;
	}
	p->ssh = 0;
	if (p->fd >= 0) { close(p->fd); p->fd = -1; }
	p->frev = 0;
	p->inbound = 0;
	p->netq_len = 0;
	p->telnet = p->server = 0;
	p->plus = 0;
	p->rings = 0;
	memset(p->peer_tt, 0, sizeof p->peer_tt);
	p->peer_c = p->peer_r = 0;
}

static void hangup(chan *p, int rc)
{
	conn_close(p);
	set_state(p, idle_state(p));
	if (rc != VTN_RC_NONE) result(p, rc);
}

static void listen_close(chan *p)
{
	if (p->lfd >= 0) close(p->lfd);
	p->lfd = -1;
	p->lport = 0;
	p->lrev = 0;
}

static void pty_close(chan *p)
{
	if (p->pfd >= 0)
	{
		char b[sizeof p->pts];
		ssize_t n = readlink(p->link, b, sizeof b - 1);
		if (n > 0 && (b[n] = 0, !strcmp(b, p->pts))) unlink(p->link);
		vlog("%s: pty %s closed\n", p->label, p->link);
		close(p->pfd);
	}
	p->pfd = -1;
	p->slave = 0;
	p->pstop = 0;
	p->ptyq_len = 0;
	p->link[0] = p->pts[0] = 0;
}

// ---- telnet (client when dialling, server for incoming calls) ----

static int us_ok(chan *p, int o)
{
	if (p->server) return o == O_BINARY || o == O_ECHO || o == O_SGA;
	return o == O_BINARY || o == O_SGA || o == O_TTYPE || (o == O_NAWS && !p->noscr);
}

static int him_ok(chan *p, int o)
{
	if (p->server) return o == O_BINARY || o == O_SGA || o == O_TTYPE || o == O_NAWS;
	return o == O_BINARY || o == O_ECHO || o == O_SGA;
}

static void tn_cmd(chan *p, int c, int o)
{
	uint8_t b[3] = { IAC, (uint8_t)c, (uint8_t)o };
	net_put(p, b, 3);
}

static void tn_iac(chan *p, int c)
{
	uint8_t b[2] = { IAC, (uint8_t)c };
	net_put(p, b, 2);
}

static void tn_put_escaped(chan *p, uint8_t v)
{
	net_put(p, &v, 1);
	if (v == IAC) net_put(p, &v, 1);
}

static void tn_naws(chan *p, int c, int r)
{
	uint8_t h[3] = { IAC, SB, O_NAWS };
	net_put(p, h, 3);
	tn_put_escaped(p, c >> 8);
	tn_put_escaped(p, c & 0xFF);
	tn_put_escaped(p, r >> 8);
	tn_put_escaped(p, r & 0xFF);
	tn_iac(p, SE);
	p->naws_c = c;
	p->naws_r = r;
}

static void tn_start(chan *p)
{
	memset(p->us, 0, sizeof p->us);
	memset(p->us_req, 0, sizeof p->us_req);
	memset(p->him, 0, sizeof p->him);
	memset(p->him_req, 0, sizeof p->him_req);
	p->ts = TN_DATA;
	p->naws_c = p->naws_r = -1;
	if (p->server)
	{
		tn_cmd(p, WILL, O_ECHO); p->us_req[O_ECHO] = 1;
		tn_cmd(p, WILL, O_SGA); p->us_req[O_SGA] = 1;
		tn_cmd(p, DO, O_SGA); p->him_req[O_SGA] = 1;
		tn_cmd(p, DO, O_TTYPE); p->him_req[O_TTYPE] = 1;
		tn_cmd(p, DO, O_NAWS); p->him_req[O_NAWS] = 1;
		return;
	}
	tn_cmd(p, DO, O_SGA); p->him_req[O_SGA] = 1;
	tn_cmd(p, WILL, O_TTYPE); p->us_req[O_TTYPE] = 1;
	p->noscr_tn = p->noscr;
	if (!p->noscr) { tn_cmd(p, WILL, O_NAWS); p->us_req[O_NAWS] = 1; }
}

// A port without a screen withdraws NAWS; one that gains a screen offers it.
static void tn_screen(chan *p)
{
	if (p->noscr == p->noscr_tn) return;
	p->noscr_tn = p->noscr;
	if (p->noscr)
	{
		if (p->us[O_NAWS] || p->us_req[O_NAWS]) tn_cmd(p, WONT, O_NAWS);
		p->us[O_NAWS] = p->us_req[O_NAWS] = 0;
	}
	else if (!p->us[O_NAWS] && !p->us_req[O_NAWS])
	{
		tn_cmd(p, WILL, O_NAWS);
		p->us_req[O_NAWS] = 1;
	}
}

static void tn_option(chan *p, int c, int o)
{
	switch (c)
	{
	case DO:
		if (!us_ok(p, o)) { tn_cmd(p, WONT, o); break; }
		if (!p->us[o])
		{
			p->us[o] = 1;
			if (!p->us_req[o]) tn_cmd(p, WILL, o);
			if (o == O_NAWS) tn_naws(p, p->cols, p->rows);
		}
		p->us_req[o] = 0;
		break;
	case DONT:
		if (p->us[o] || p->us_req[o])
		{
			if (!p->us_req[o]) tn_cmd(p, WONT, o);
			p->us[o] = p->us_req[o] = 0;
		}
		break;
	case WILL:
		if (!him_ok(p, o)) { tn_cmd(p, DONT, o); break; }
		if (!p->him[o])
		{
			p->him[o] = 1;
			if (!p->him_req[o]) tn_cmd(p, DO, o);
			if (o == O_TTYPE)
			{
				uint8_t s[6] = { IAC, SB, O_TTYPE, 1 /* SEND */, IAC, SE };
				net_put(p, s, 6);
			}
		}
		p->him_req[o] = 0;
		break;
	case WONT:
		if (p->him[o] || p->him_req[o])
		{
			if (!p->him_req[o]) tn_cmd(p, DONT, o);
			p->him[o] = p->him_req[o] = 0;
		}
		break;
	}
}

static void tn_subneg(chan *p)
{
	if (p->sb_over || p->sblen < 2) return;
	if (p->server)
	{
		if (p->sb[0] == O_TTYPE && p->sb[1] == 0 /* IS */)
		{
			int n = p->sblen - 2 < 8 ? p->sblen - 2 : 8;
			memset(p->peer_tt, 0, sizeof p->peer_tt);
			memcpy(p->peer_tt, p->sb + 2, n);
		}
		else if (p->sb[0] == O_NAWS && p->sblen == 5)
		{
			p->peer_c = (p->sb[1] << 8) | p->sb[2];
			p->peer_r = (p->sb[3] << 8) | p->sb[4];
		}
		return;
	}
	if (p->sb[0] == O_TTYPE && p->sb[1] == 1 /* SEND */)
	{
		const char *name = model[0] ? model : "VT100";
		uint8_t h[4] = { IAC, SB, O_TTYPE, 0 /* IS */ };
		net_put(p, h, 4);
		net_put(p, name, strlen(name));
		tn_iac(p, SE);
	}
}

// Bytes from the network to the core.
static void tn_rx(chan *p, const uint8_t *d, int n)
{
	for (int i = 0; i < n; i++)
	{
		uint8_t b = d[i];
		if (!p->telnet) { core_put(p, &b, 1); continue; }
		switch (p->ts)
		{
		case TN_CR:
			p->ts = TN_DATA;
			// CR NUL is CR; a server also takes CR LF as CR
			if (b == 0 || (b == '\n' && p->server)) break;
			// fall through
		case TN_DATA:
			if (b == IAC) p->ts = TN_IAC;
			else
			{
				core_put(p, &b, 1);
				if (b == '\r' && !p->him[O_BINARY]) p->ts = TN_CR;
			}
			break;
		case TN_IAC:
			p->ts = TN_DATA;
			if (b == IAC) core_put(p, &b, 1);
			else if (b >= WILL) { p->tcmd = b; p->ts = TN_OPT; }
			else if (b == SB) { p->sblen = 0; p->sb_over = 0; p->ts = TN_SB; }
			else if (b == BRK) p->brk_in++;
			break;
		case TN_OPT:
			tn_option(p, p->tcmd, b);
			p->ts = TN_DATA;
			break;
		case TN_SB:
			if (b == IAC) p->ts = TN_SB_IAC;
			else if (p->sblen < (int)sizeof p->sb) p->sb[p->sblen++] = b;
			else p->sb_over = 1;
			break;
		case TN_SB_IAC:
			if (b == SE) { tn_subneg(p); p->ts = TN_DATA; }
			else
			{
				if (b == IAC && p->sblen < (int)sizeof p->sb) p->sb[p->sblen++] = b;
				p->ts = TN_SB;
			}
			break;
		}
	}
}

// One byte from the core to the network.
static void tn_tx(chan *p, uint8_t b)
{
	if (!p->telnet) { net_put(p, &b, 1); return; }
	tn_put_escaped(p, b);
	if (b == '\r' && !p->us[O_BINARY]) net_put(p, "", 1);
}

// ---- connection ----

static int net_read(chan *p, uint8_t *b, int n)
{
	if (p->ssl)
	{
		int r = ossl.read(p->ssl, b, n);
		if (r > 0) return r;
		int e = ossl.get_error(p->ssl, r);
		if (e == 2 || e == 3) return 0;
		return -1;
	}
	int r = p->ssh ? (int)read(p->fd, b, n) : recv(p->fd, b, n, MSG_DONTWAIT);
	if (r > 0) return r;
	if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) return 0;
	// ssh closed the pty: its exit status ends the call
	if (p->ssh && p->pid > 0) return 0;
	return -1;
}

static int net_flush(chan *p)
{
	while (p->netq_len)
	{
		int r;
		if (p->ssl)
		{
			r = ossl.write(p->ssl, p->netq, p->netq_len);
			if (r <= 0)
			{
				int e = ossl.get_error(p->ssl, r);
				return (e == 2 || e == 3) ? 0 : -1;
			}
		}
		else
		{
			r = p->ssh ? (int)write(p->fd, p->netq, p->netq_len) : send(p->fd, p->netq, p->netq_len, MSG_DONTWAIT | MSG_NOSIGNAL);
			if (r < 0) return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ? 0 : -1;
		}
		memmove(p->netq, p->netq + r, p->netq_len - r);
		p->netq_len -= r;
	}
	return 0;
}

static void ssh_dial(chan *p, const char *s);

static void dial(chan *p, const char *s, int force_tls, uint64_t now)
{
	while (isspace((unsigned char)*s)) s++;
	if (!force_tls && !strncasecmp(s, "ssh:", 4)) { ssh_dial(p, s + 4); return; }
	if (parse_target(s, &p->tg, force_tls) < 0)
	{
		snprintf(p->err, sizeof p->err, "bad dial string");
		result(p, VTN_RC_ERROR);
		return;
	}
	if (p->tg.tls && !tls_load())
	{
		snprintf(p->err, sizeof p->err, "no TLS library");
		result(p, VTN_RC_NOCARRIER);
		return;
	}
	p->dns = dns_start(p->tg.host, p->tg.port);
	if (!p->dns)
	{
		snprintf(p->err, sizeof p->err, "no thread for lookup");
		result(p, VTN_RC_NOCARRIER);
		return;
	}
	p->err[0] = 0;
	p->deadline = now + (uint64_t)p->s7 * 1000;
	set_state(p, T_DNS);
	vlog("%s: dialling %s:%d%s%s\n", p->label, p->tg.host, p->tg.port, p->tg.tls ? " tls" : "", p->tg.raw ? " raw" : "");
}

// The connection is lost or could not be made.
static void fail(chan *p, const char *why)
{
	if (why != p->err) snprintf(p->err, sizeof p->err, "%s", why);
	vlog("%s: %s%s%s\n", p->label, p->inbound ? "" : p->tg.host, p->inbound ? "" : ": ", p->err);
	if (p->mode == VTN_M_RAW) conn_close(p);
	else hangup(p, VTN_RC_NOCARRIER);
}

static void online(chan *p, int telnet, int server)
{
	p->telnet = telnet;
	p->server = server;
	p->netq_len = 0;
	if (p->telnet) tn_start(p);
	set_state(p, T_ONLINE);
	p->last_tx = 0;
	p->plus = 0;
	result(p, VTN_RC_CONNECT);
}

static void tls_begin(chan *p)
{
	SSL_CTX *c = tls_ctx(p->tg.verify);
	if (c && p->tg.verify && !ossl.have_ca) { fail(p, "no CA bundle; dial with ,noverify"); return; }
	if (!c || !(p->ssl = ossl.ssl_new(c))) { fail(p, "TLS setup failed"); return; }
	ossl.set_fd(p->ssl, p->fd);
	unsigned char tmp[16];
	int is_ip = inet_pton(AF_INET, p->tg.host, tmp) == 1 || inet_pton(AF_INET6, p->tg.host, tmp) == 1;
	if (!is_ip) ossl.ssl_ctrl(p->ssl, 55 /* SSL_CTRL_SET_TLSEXT_HOSTNAME */, 0, p->tg.host);
	if (p->tg.verify)
	{
		if (is_ip) ossl.param_set1_ip_asc(ossl.get0_param(p->ssl), p->tg.host);
		else ossl.set1_host(p->ssl, p->tg.host);
	}
	set_state(p, T_TLS);
}

static void tcp_next(chan *p)
{
	for (; p->ai_cur; p->ai_cur = p->ai_cur->ai_next)
	{
		struct addrinfo *a = p->ai_cur;
		int fd = socket(a->ai_family, a->ai_socktype | SOCK_NONBLOCK | SOCK_CLOEXEC, a->ai_protocol);
		if (fd < 0) continue;
		int one = 1;
		setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
		if (connect(fd, a->ai_addr, a->ai_addrlen) == 0 || errno == EINPROGRESS)
		{
			p->fd = fd;
			p->frev = 0;
			p->ai_cur = a->ai_next;
			set_state(p, T_TCP);
			return;
		}
		snprintf(p->err, sizeof p->err, "%s", strerror(errno));
		close(fd);
	}
	fail(p, p->err[0] ? p->err : "connect failed");
}

static void conn_step(chan *p, uint64_t now)
{
	if (p->st >= T_DNS && p->st <= T_TLS && now > p->deadline) { fail(p, "timeout"); return; }
	if (p->st == T_DNS)
	{
		if (!__atomic_load_n(&p->dns->done, __ATOMIC_ACQUIRE)) return;
		dns_job *j = p->dns;
		p->dns = NULL;
		if (j->err || !j->res)
		{
			char why[96];
			snprintf(why, sizeof why, "lookup: %s", gai_strerror(j->err));
			dns_release(j);
			fail(p, why);
			return;
		}
		p->ai = p->ai_cur = j->res;
		j->res = NULL;
		dns_release(j);
		p->err[0] = 0;
		tcp_next(p);
	}
	if (p->st == T_TCP)
	{
		struct pollfd pf = { p->fd, POLLOUT, 0 };
		if (poll(&pf, 1, 0) <= 0) return;
		int e = 0;
		socklen_t l = sizeof e;
		getsockopt(p->fd, SOL_SOCKET, SO_ERROR, &e, &l);
		if (e)
		{
			snprintf(p->err, sizeof p->err, "%s", strerror(e));
			close(p->fd);
			p->fd = -1;
			tcp_next(p);
			return;
		}
		freeaddrinfo(p->ai);
		p->ai = p->ai_cur = NULL;
		if (p->tg.tls) tls_begin(p);
		else { online(p, !p->tg.raw, 0); return; }
	}
	if (p->st == T_TLS)
	{
		ossl.err_clear();
		int r = ossl.connect(p->ssl);
		if (r == 1) { online(p, !p->tg.raw, 0); return; }
		int e = ossl.get_error(p->ssl, r);
		if (e == 2 || e == 3) return;
		long v = ossl.verify_result(p->ssl);
		char why[96];
		if (v) snprintf(why, sizeof why, "TLS verify: %s", ossl.verify_str(v));
		else
		{
			char es[80] = "";
			unsigned long ec = ossl.err_get();
			if (ec) ossl.err_str(ec, es, sizeof es);
			snprintf(why, sizeof why, "TLS: %s", es[0] ? es : "handshake failed");
		}
		fail(p, why);
	}
}

// An incoming call in dial-out mode: RING until S0 rings or ATA.
static void ring_step(chan *p, uint64_t now)
{
	if (p->st != T_RING) return;
	if (p->frev & (POLLIN | POLLHUP | POLLERR))
	{
		char c;
		int r = recv(p->fd, &c, 1, MSG_PEEK | MSG_DONTWAIT);
		if (r == 0 || (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR))
		{
			vlog("%s: caller left while ringing\n", p->label);
			hangup(p, VTN_RC_NONE);
			return;
		}
	}
	if (now - p->ring_t >= RING_MS)
	{
		p->ring_t = now;
		p->rings++;
		result(p, VTN_RC_RING);
	}
	if (p->s0 && p->rings >= p->s0) online(p, 1, 1);
}

// ---- AT commands ----

static int num(const char **s)
{
	int v = 0;
	while (isdigit((unsigned char)**s)) v = v * 10 + *(*s)++ - '0';
	return v;
}

static void at_line(chan *p, const char *ln, uint64_t now)
{
	const char *s = ln + 2;
	char b[128];
	while (*s)
	{
		int c = toupper((unsigned char)*s++);
		int n;
		switch (c)
		{
		case ' ': break;
		case 'D':
		{
			int tls = 0;
			int d = toupper((unsigned char)*s);
			if (d == 'T' || d == 'P') s++;
			else if (d == 'S' && strncasecmp(s, "ssh:", 4)) { tls = 1; s++; }
			if (p->st == T_ESCAPED || p->st == T_RING) { result(p, VTN_RC_ERROR); return; }
			snprintf(p->last, sizeof p->last, "%s", ln);
			dial(p, s, tls, now);
			return;
		}
		case 'A':
			num(&s);
			if (p->st != T_RING) { result(p, VTN_RC_NOCARRIER); return; }
			online(p, 1, 1);
			return;
		case 'E': p->echo = num(&s) ? 1 : 0; break;
		case 'V': p->verbose = num(&s) ? 1 : 0; break;
		case 'Q': p->quiet = num(&s) ? 1 : 0; break;
		case 'H':
			num(&s);
			if (p->st == T_ESCAPED || p->st == T_RING) hangup(p, VTN_RC_NONE);
			break;
		case 'Z':
			num(&s);
			if (p->st == T_ESCAPED || p->st == T_RING) hangup(p, VTN_RC_NONE);
			modem_defaults(p);
			break;
		case 'O':
			num(&s);
			if (p->st != T_ESCAPED) { result(p, VTN_RC_NOCARRIER); return; }
			set_state(p, T_ONLINE);
			result(p, VTN_RC_CONNECT);
			return;
		case 'I':
			n = num(&s);
			if (n == 3) snprintf(b, sizeof b, "\r\n%s", p->err[0] ? p->err : "no error");
			else snprintf(b, sizeof b, "\r\nVT-NETD");
			core_puts(p, b);
			break;
		case 'S':
			n = num(&s);
			if (*s == '=')
			{
				s++;
				int v = num(&s);
				if (n == 0) p->s0 = v > 255 ? 255 : v;
				else if (n == 2) p->s2 = v;
				else if (n == 7) p->s7 = v ? v : 1;
				else if (n == 12) p->s12 = v;
			}
			else if (*s == '?')
			{
				s++;
				snprintf(b, sizeof b, "\r\n%03d", n == 0 ? p->s0 : n == 2 ? p->s2 : n == 7 ? p->s7 : n == 12 ? p->s12 : 0);
				core_puts(p, b);
			}
			break;
		case '&':
			c = toupper((unsigned char)*s++);
			n = num(&s);
			if (c == 'D' && n <= 2) p->amp_d = n;
			else if (c == 'C' && n <= 1) p->amp_c = n;
			else if (c == 'K' && n <= 6) p->amp_k = n;
			else if (c == 'F') modem_defaults(p);
			else if (c != 'W') { result(p, VTN_RC_ERROR); return; }
			break;
		case 'X': case 'M': case 'L': case 'B': num(&s); break;
		default: result(p, VTN_RC_ERROR); return;
		}
	}
	result(p, VTN_RC_OK);
}

static void at_byte(chan *p, uint8_t b, uint64_t now)
{
	if (p->st == T_DNS || p->st == T_TCP || p->st == T_TLS)
	{
		// any key aborts a dial
		hangup(p, VTN_RC_NOCARRIER);
		return;
	}
	if (p->echo) core_put(p, &b, 1);
	if (b == '\r')
	{
		p->line[p->llen] = 0;
		p->llen = 0;
		if ((p->line[0] | 0x20) == 'a' && (p->line[1] | 0x20) == 't') at_line(p, p->line, now);
		return;
	}
	if (b == 8 || b == 127)
	{
		if (p->llen) { p->llen--; if (p->echo) core_puts(p, " \b"); }
		return;
	}
	if (b == '/' && p->llen == 1 && (p->line[0] | 0x20) == 'a')
	{
		p->llen = 0;
		if (p->last[0]) { if (p->echo) core_puts(p, "\r"); at_line(p, p->last, now); }
		return;
	}
	if (b < ' ') return;
	if (p->llen < (int)sizeof p->line - 1) p->line[p->llen++] = b;
}

// ---- listeners ----

static void listen_open(chan *p, int idx, uint64_t now)
{
	if (now < p->lretry) return;
	int pn = port_base + idx;
	char ps[8];
	snprintf(ps, sizeof ps, "%d", pn);
	struct addrinfo hints, *res = NULL;
	memset(&hints, 0, sizeof hints);
	hints.ai_flags = AI_PASSIVE | AI_NUMERICHOST | AI_NUMERICSERV;
	hints.ai_socktype = SOCK_STREAM;
	const char *why = NULL;
	int fd = -1;
	if (pn <= 0 || pn > 65535) why = "port out of range";
	else if (getaddrinfo(bind_addr, ps, &hints, &res) || !res) why = "bad bind address";
	else if ((fd = socket(res->ai_family, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0)) < 0) why = strerror(errno);
	else
	{
		int one = 1;
		setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
		if (bind(fd, res->ai_addr, res->ai_addrlen) || listen(fd, 2)) why = strerror(errno);
	}
	if (res) freeaddrinfo(res);
	if (why)
	{
		if (fd >= 0) close(fd);
		if (!p->lfail) vlog("%s: cannot listen on %s:%d: %s\n", p->label, bind_addr, pn, why);
		p->lfail = 1;
		p->lretry = now + RETRY_MS;
		return;
	}
	p->lfd = fd;
	p->lport = pn;
	p->lrev = 0;
	p->lfail = 0;
	vlog("%s: listening on %s:%d\n", p->label, bind_addr, pn);
}

static void accept_in(chan *p, uint64_t now)
{
	struct sockaddr_storage sa;
	socklen_t sl = sizeof sa;
	int fd = accept4(p->lfd, (struct sockaddr *)&sa, &sl, SOCK_NONBLOCK | SOCK_CLOEXEC);
	if (fd < 0) return;
	char host[64] = "?", serv[8] = "";
	getnameinfo((struct sockaddr *)&sa, sl, host, sizeof host, serv, sizeof serv, NI_NUMERICHOST | NI_NUMERICSERV);
	int take = p->fd < 0 && !p->dns && (p->mode != VTN_M_DIAL || p->st == T_CMD);
	if (!take)
	{
		static const char busy[] = "port busy\r\n";
		if (send(fd, busy, sizeof busy - 1, MSG_DONTWAIT | MSG_NOSIGNAL) < 0) {}
		close(fd);
		vlog("%s: refused %s, port busy\n", p->label, host);
		return;
	}
	int one = 1;
	setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
	p->fd = fd;
	p->frev = 0;
	p->inbound = 1;
	p->err[0] = 0;
	vlog("%s: call from %s:%s\n", p->label, host, serv);
	if (p->mode == VTN_M_ANSWER) online(p, 1, 1);
	else if (p->mode == VTN_M_DIAL)
	{
		set_state(p, T_RING);
		p->rings = 1;
		p->ring_t = now;
		result(p, VTN_RC_RING);
		if (p->s0 && p->rings >= p->s0) online(p, 1, 1);
	}
}

// ---- pty ----

static void pty_open(chan *p, int idx, uint64_t now)
{
	if (now < p->pretry) return;
	const char *why = NULL;
	char pts[64];
	int m = posix_openpt(O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
	if (m < 0 || grantpt(m) || unlockpt(m) || ptsname_r(m, pts, sizeof pts)) why = strerror(errno);
	else
	{
		// raw from the start: no echo, no CR mapping, 8 bits; XON/XOFF
		// output flow control as on any new tty
		int s = open(pts, O_RDWR | O_NOCTTY | O_CLOEXEC);
		struct termios t;
		if (s < 0 || tcgetattr(s, &t)) why = strerror(errno);
		else
		{
			cfmakeraw(&t);
			t.c_cflag |= CLOCAL;
			t.c_iflag |= IXON;
			if (tcsetattr(s, TCSANOW, &t)) why = strerror(errno);
		}
		if (s >= 0) close(s);
	}
	char link[sizeof p->link];
	if (!why)
	{
		snprintf(link, sizeof link, "%s/%s", pty_dir, p->label);
		for (int j = 0; j < VTN_MAXPORTS; j++)
			if (j != idx && ports[j].c.pfd >= 0 && !strcmp(ports[j].c.link, link))
			{
				snprintf(link, sizeof link, "%s/%s-%d", pty_dir, p->label, idx);
				break;
			}
		struct stat st;
		if (mkdir(pty_dir, 0755) && errno != EEXIST) why = strerror(errno);
		else if (!lstat(link, &st) && !S_ISLNK(st.st_mode)) why = "a file is in the way";
		else
		{
			unlink(link);
			if (symlink(pts, link)) why = strerror(errno);
		}
	}
	if (why)
	{
		if (m >= 0) close(m);
		if (!p->pfail) vlog("%s: no pty: %s\n", p->label, why);
		p->pfail = 1;
		p->pretry = now + RETRY_MS;
		return;
	}
	p->pfd = m;
	p->pfail = 0;
	p->pstop = 0;
	p->ws_c = p->ws_r = 0;
	p->prev = POLLHUP;   // the slave is closed until someone opens it
	p->slave = 0;
	snprintf(p->pts, sizeof p->pts, "%s", pts);
	snprintf(p->link, sizeof p->link, "%s", link);
	snprintf(p->plabel, sizeof p->plabel, "%s", p->label);
	vlog("%s: pty %s -> %s\n", p->label, p->link, p->pts);
}

// The pty's window size follows the screen; 0 x 0 (unknown) without one.
static void pty_winsz(chan *p)
{
	int c = p->noscr ? 0 : p->cols, r = p->noscr ? 0 : p->rows;
	int fd = p->ssh ? p->fd : p->pfd;
	if (fd < 0 || (c == p->ws_c && r == p->ws_r)) return;
	struct winsize ws;
	memset(&ws, 0, sizeof ws);
	ws.ws_col = (unsigned short)c;
	ws.ws_row = (unsigned short)r;
	if (ioctl(fd, TIOCSWINSZ, &ws) == 0) { p->ws_c = c; p->ws_r = r; }
}

// The slave opened or closed, from the last poll.
static void pty_watch(chan *p)
{
	if (p->pfd < 0) return;
	int open = !(p->prev & POLLHUP);
	if (open != p->slave)
	{
		vlog("%s: %s %s\n", p->label, p->link, open ? "opened" : "closed");
		p->slave = open;
		p->ptyq_len = 0;
		p->ev_seq++;
	}
}

// Queued bytes to the slave, the slave's bytes to coreq (also those
// written just before the slave closed). gate: read only while coreq
// holds less, and fill it to no more; 0: while 1 KB is free.
static void pty_io(chan *p, int gate)
{
	if (p->pfd < 0) return;
	if (p->slave && p->ptyq_len)
	{
		ssize_t r = write(p->pfd, p->ptyq, p->ptyq_len);
		if (r > 0)
		{
			memmove(p->ptyq, p->ptyq + r, p->ptyq_len - r);
			p->ptyq_len -= (int)r;
			// with IXANY any byte restarts the slave
			struct termios t;
			if (p->pstop == 1 && !tcgetattr(p->pfd, &t) && (t.c_iflag & IXANY)) p->pstop = 0;
		}
		else if (r < 0 && errno != EAGAIN && errno != EINTR) p->ptyq_len = 0;
	}
	int n = gate ? gate - p->coreq_len : COREQ - p->coreq_len >= 1024 ? 1024 : 0;
	if ((p->prev & POLLIN) && n > 0)
	{
		uint8_t buf[1024];
		ssize_t r = read(p->pfd, buf, n < (int)sizeof buf ? n : sizeof buf);
		if (r > 0) core_put(p, buf, (int)r);
	}
}

// TCOOFF, or TCOOFF then TCOON (which also ends a stop by VSTOP), on the
// slave side.
static int pty_tcflow(chan *p, int on)
{
	int s = open(p->pts, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
	if (s < 0) return -1;
	int r = ioctl(s, TCXONC, TCOOFF);
	if (!r && on) r = ioctl(s, TCXONC, TCOON);
	close(s);
	return r;
}

// Stop or restart the slave's output, as a UART's receiver passes
// XOFF/XON to the line discipline: a writer then blocks in write(). Its
// VSTOP/VSTART go in as input; when that input is full, TCXONC instead.
static void pty_hold(chan *p, int stop)
{
	if (p->pfd < 0 || !!stop == !!p->pstop) return;
	if (p->pstop == 2) { if (!pty_tcflow(p, 1)) p->pstop = 0; return; }
	struct termios t;
	if (tcgetattr(p->pfd, &t)) return;
	// IXON cleared: the line discipline restarted a stop by VSTOP itself
	if (!stop && p->pstop == 1 && !(t.c_iflag & IXON)) { p->pstop = 0; return; }
	uint8_t c = t.c_cc[stop ? VSTOP : VSTART];
	if ((t.c_iflag & IXON) && c != (uint8_t)_POSIX_VDISABLE && write(p->pfd, &c, 1) == 1)
		p->pstop = stop ? 1 : 0;
	else if (!pty_tcflow(p, !stop)) p->pstop = stop ? 2 : 0;
}

// Bytes the slave has written that vt-netd has not read.
static int pty_inq(chan *p)
{
	int n = 0;
	return ioctl(p->pfd, FIONREAD, &n) ? 0 : n;
}

// ---- commands on a pty ----

static void tty_line(int fd)
{
	struct termios t;
	if (tcgetattr(fd, &t)) return;
	// a terminal line as a getty leaves it
	t.c_iflag = BRKINT | ICRNL | IXON | IMAXBEL;
	t.c_oflag = OPOST | ONLCR;
	t.c_lflag = ISIG | ICANON | ECHO | ECHOE | ECHOK | ECHOCTL | ECHOKE | IEXTEN;
	tcsetattr(fd, TCSANOW, &t);
}

// Run file (looked up in PATH) with argv as the session leader on the pty
// slave pts, TERM name or else from the model. -1 if it could not be started.
static pid_t pty_spawn(const char *pts, const char *file, char *const argv[], const char *name)
{
	char term[40] = "TERM=vt100";
	if (name) snprintf(term, sizeof term, "TERM=%s", name);
	else if (!strncmp(model, "VT", 2) && isdigit((unsigned char)model[2])) snprintf(term, sizeof term, "TERM=vt%.3s", model + 2);
	int n = 0;
	while (environ[n]) n++;
	char **env = (char **)calloc(n + 2, sizeof *env);
	if (!env) return -1;
	int k = 0;
	for (int i = 0; i < n; i++)
		if (strncmp(environ[i], "TERM=", 5)) env[k++] = environ[i];
	env[k++] = term;
	// The slave stays open from here into the child, so the master never
	// sees it closed before the command runs.
	int s = open(pts, O_RDWR | O_NOCTTY | O_CLOEXEC);
	pid_t pid = s < 0 ? -1 : fork();
	if (pid == 0)
	{
		setsid();
		ioctl(s, TIOCSCTTY, 0);
		dup2(s, 0);
		dup2(s, 1);
		dup2(s, 2);
		if (s <= 2) fcntl(s, F_SETFD, 0);
		int max = (int)sysconf(_SC_OPEN_MAX);
		for (int fd = 3; fd < (max > 0 && max < 4096 ? max : 4096); fd++) close(fd);
		signal(SIGPIPE, SIG_DFL);
		sigset_t none;
		sigemptyset(&none);
		sigprocmask(SIG_SETMASK, &none, NULL);
		execvpe(file, argv, env);
		dprintf(2, "%s: %s\n", file, strerror(errno));
		_exit(127);
	}
	if (s >= 0) close(s);
	free(env);
	return pid;
}

// 1 if file is a program execvp would find.
static int have_prog(const char *file)
{
	if (strchr(file, '/')) return !access(file, X_OK);
	const char *path = getenv("PATH");
	if (!path) path = "/usr/bin:/bin";
	char b[256];
	for (const char *d = path;; d++)
	{
		const char *e = strchr(d, ':');
		int l = e ? (int)(e - d) : (int)strlen(d);
		snprintf(b, sizeof b, "%.*s/%s", l, l ? d : ".", file);
		if (!access(b, X_OK)) return 1;
		if (!e) return 0;
		d = e;
	}
}

// ATD ssh:[user@]host[:port]: the ssh client on a pty of its own, CONNECT
// once it runs.
static void ssh_dial(chan *p, const char *s)
{
	char user[33], host[128];
	int port;
	if (parse_ssh(s, user, sizeof user, host, sizeof host, &port) < 0)
	{
		snprintf(p->err, sizeof p->err, "bad dial string");
		result(p, VTN_RC_ERROR);
		return;
	}
	const char *why = NULL;
	char pts[64];
	int m = -1;
	if (!have_prog(ssh_path)) why = "no ssh client";
	else if ((m = posix_openpt(O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)) < 0 || grantpt(m) || unlockpt(m) ||
		ptsname_r(m, pts, sizeof pts))
		why = strerror(errno);
	if (!why)
	{
		tty_line(m);
		conn_close(p);
		p->fd = m;
		p->ssh = 1;
		p->ssh_end = 0;
		p->ws_c = p->ws_r = -1;
		pty_winsz(p);
		char ps[8], dest[sizeof user + sizeof host];
		snprintf(ps, sizeof ps, "%d", port);
		snprintf(dest, sizeof dest, "%s%s%s", user, *user ? "@" : "", host);
		const char *argv[7];
		int a = 0;
		argv[a++] = "ssh";
		if (port) { argv[a++] = "-p"; argv[a++] = ps; }
		argv[a++] = "--";
		argv[a++] = dest;
		argv[a] = NULL;
		p->pid = pty_spawn(pts, ssh_path, (char *const *)argv, strcmp(ssh_term, "model") ? ssh_term : NULL);
		if (p->pid < 0)
		{
			why = strerror(errno);
			p->pid = 0;
			conn_close(p);
			m = -1;
		}
	}
	if (why)
	{
		if (m >= 0) close(m);
		snprintf(p->err, sizeof p->err, "ssh: %s", why);
		vlog("%s: %s\n", p->label, p->err);
		result(p, VTN_RC_NOCARRIER);
		return;
	}
	p->err[0] = 0;
	snprintf(p->tg.host, sizeof p->tg.host, "%s", host);
	p->tg.port = port;
	vlog("%s: ssh %s%s%s, pid %d\n", p->label, user, *user ? "@" : "", host, (int)p->pid);
	online(p, 0, 0);
}

// Window size to ssh; its end (once its output is read) is the hang-up.
static void ssh_step(chan *p, uint64_t now)
{
	if (!p->ssh || p->fd < 0) return;
	pty_winsz(p);
	int st;
	if (p->pid > 0 && waitpid(p->pid, &st, WNOHANG) == p->pid)
	{
		p->pid = 0;
		p->ssh_end = now ? now : 1;
		snprintf(p->err, sizeof p->err, "ssh ended, status %d", WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st));
	}
	if (p->ssh_end && (!(p->frev & POLLIN) || now - p->ssh_end >= 2000)) fail(p, p->err);
}

// ---- XON/XOFF from the core's line ----

// Whether DC1/DC3 from the core are flow control: raw mode follows the
// pty's IXON, IXANY, VSTART and VSTOP, as its line discipline would,
// also after the writer has closed it (a TCP client alone gets a
// transparent pipe); dial-out follows &K4. Clearing it restarts RX.
static void flow_update(port *pt, int mode)
{
	chan *p = &pt->c;
	pt->fc = 0;
	pt->ixany = 0;
	pt->c_stop = DC3;
	pt->c_start = DC1;
	struct termios t;
	if (mode == VTN_M_RAW && p->pfd >= 0 && (p->slave || p->fd < 0) && !tcgetattr(p->pfd, &t) && (t.c_iflag & IXON))
	{
		pt->fc = 1;
		pt->ixany = !!(t.c_iflag & IXANY);
		pt->c_stop = t.c_cc[VSTOP];
		pt->c_start = t.c_cc[VSTART];
	}
	else if (mode == VTN_M_DIAL) pt->fc = p->amp_k == 4;
	if (!pt->fc) pt->xoff = 0;
}

// One byte from the core: 1 if it was flow control (consumed).
static int flow_byte(port *pt, uint8_t b)
{
	if (!pt->fc) return 0;
	int stop = b == pt->c_stop && b != (uint8_t)_POSIX_VDISABLE;
	int start = b == pt->c_start && b != (uint8_t)_POSIX_VDISABLE;
	if (stop && start) pt->xoff = !pt->xoff;
	else if (stop) pt->xoff = 1;
	else if (start) pt->xoff = 0;
	else
	{
		if (pt->ixany) pt->xoff = 0;
		return 0;
	}
	return 1;
}

// ---- connection data ----

// A byte from the terminal on a dial-out line: AT command, or data with
// +++ escape detection.
static void dial_tx(chan *p, uint8_t b, uint64_t now)
{
	if (p->st != T_ONLINE) { at_byte(p, b, now); return; }
	if (b == p->s2 && p->plus < 3 &&
		(p->plus ? now - p->last_plus < (uint64_t)p->s12 * 20 : now - p->last_tx >= (uint64_t)p->s12 * 20))
	{
		p->plus++;
		p->last_plus = now;
	}
	else p->plus = 0;
	p->last_tx = now;
	tn_tx(p, b);
}

// +++ followed by the guard time: command mode.
static void dial_tick(chan *p, uint64_t now)
{
	if (p->st == T_ONLINE && p->plus == 3 && now - p->last_plus >= (uint64_t)p->s12 * 20)
	{
		p->plus = 0;
		set_state(p, T_ESCAPED);
		result(p, VTN_RC_OK);
	}
}

// Socket traffic of a connected chan: netq out, received data to coreq.
static void net_io(chan *p)
{
	int conn = p->fd >= 0 && (p->st == T_ONLINE || p->st == T_ESCAPED || p->st == T_RAW);
	if (conn)
	{
		if (p->telnet && !p->server) tn_screen(p);
		if (p->telnet && !p->server && p->us[O_NAWS] && (p->cols != p->naws_c || p->rows != p->naws_r))
			tn_naws(p, p->cols, p->rows);
		if (net_flush(p) < 0) { fail(p, "write failed"); conn = 0; }
	}
	if (conn && p->st != T_ESCAPED && COREQ - p->coreq_len >= 1024 && (p->ssl || (p->frev & (POLLIN | POLLHUP | POLLERR))))
	{
		uint8_t buf[1024];
		int n = net_read(p, buf, sizeof buf);
		if (n < 0) fail(p, "closed");
		else if (n > 0)
		{
			tn_rx(p, buf, n);
			if (net_flush(p) < 0) fail(p, "write failed");
		}
	}
}

// A break from the terminal, as a serial line's receiver takes it: the
// slave's termios decides (ignored, SIGINT to its foreground group, else a
// NUL; the pty's line discipline would double a PARMRK mark's FF); a telnet
// peer gets IAC BRK.
static void chan_break(chan *p)
{
	if (p->fd >= 0 && p->telnet && (p->st == T_ONLINE || p->st == T_ESCAPED))
	{
		if (p->netq_len < NETQ - 2) tn_iac(p, BRK);
		return;
	}
	struct termios t;
	if (p->pfd < 0 || !p->slave || tcgetattr(p->pfd, &t) || (t.c_iflag & IGNBRK)) return;
	if (t.c_iflag & BRKINT)
	{
		if (ioctl(p->pfd, TIOCSIG, SIGINT) < 0) vlog("%s: break: %s\n", p->label, strerror(errno));
		return;
	}
	if (p->ptyq_len < PTYQ) p->ptyq[p->ptyq_len++] = 0;
}

// ---- TD/SMP sessions ----

// VT520/VT525: the host starts TD/SMP; the others start it themselves.
static int model_vt5(void) { return !strncmp(model, "VT52", 4); }

static int ssu_allowed(const chan *p)
{
	if (!ssu_auto || p->mode != VTN_M_RAW) return 0;
	for (int k = 0; k < ssu_noff; k++)
		if (!strcmp(ssu_off[k], p->label)) return 0;
	return 1;
}

static void sess_free(chan *c)
{
	if (c->pid > 0)
	{
		kill(c->pid, SIGHUP);
		reap_add(c->pid);
	}
	conn_close(c);
	pty_close(c);
	free(c);
}

static const service *svc_find(const char *name)
{
	const char *n = *name ? name : "*";
	for (int k = 0; k < nservices; k++)
		if (!strcasecmp(services[k].name, n)) return &services[k];
	return NULL;
}

// A session name usable as a pty link name, not taken on this line.
static int name_ok(const port *pt, const char *name, const char *base)
{
	if (!*name || strlen(name) > 20) return 0;
	for (const char *c = name; *c; c++)
		if (!isalnum((unsigned char)*c) && *c != '-' && *c != '_') return 0;
	char l[48];
	snprintf(l, sizeof l, "%.10s.%s", base, name);
	for (int k = 1; k <= SSU_MAX; k++)
		if (pt->ss[k] && !strcmp(pt->ss[k]->label, l)) return 0;
	return 1;
}

// Run an exec service's command on the session's pty slave.
static void sess_spawn(chan *c, const char *cmd)
{
	tty_line(c->pfd);
	const char *argv[] = { "sh", "-c", cmd, NULL };
	pid_t pid = pty_spawn(c->pts, "/bin/sh", (char *const *)argv, NULL);
	if (pid < 0) vlog("%s: exec: %s\n", c->label, strerror(errno));
	else
	{
		c->pid = pid;
		vlog("%s: exec %s, pid %d\n", c->label, cmd, (int)pid);
	}
}

// A session's size: its own word when the core gives one, else the line's.
static void sess_geom(const port *pt, int sid, chan *c)
{
	c->cols = pt->sg_c[sid] ? pt->sg_c[sid] : pt->c.cols;
	c->rows = pt->sg_r[sid] ? pt->sg_r[sid] : pt->c.rows;
	c->noscr = 0;
}

static int sess_open(void *ctx, int sid, const char *name)
{
	port *pt = (port *)ctx;
	if (pt->ss[sid]) return 1;
	const service *v = svc_find(name);
	chan *c = (chan *)calloc(1, sizeof *c);
	if (!c) return 0;
	c->fd = c->lfd = c->pfd = -1;
	modem_defaults(c);
	c->svc = v ? v->kind : SV_PTY;
	sess_geom(pt, sid, c);
	const char *b = strrchr(pt->c.link, '/');
	b = b ? b + 1 : pt->c.label;
	if (name_ok(pt, name, b)) snprintf(c->label, sizeof c->label, "%.10s.%s", b, name);
	else snprintf(c->label, sizeof c->label, "%.10s.s%d", b, sid);
	if (c->svc == SV_EXEC) c->cmd = v->arg;
	c->mode = c->svc == SV_MODEM ? VTN_M_DIAL : VTN_M_RAW;
	c->st = idle_state(c);
	if (c->svc == SV_DIAL)
	{
		dial(c, v->arg, v->tls, svc_now);
		if (c->fd < 0 && !c->dns)
		{
			vlog("%s: session %d refused: %s\n", pt->c.label, sid, c->err);
			free(c);
			return 0;
		}
	}
	pt->ss[sid] = c;
	vlog("%s: session %d open%s%s: %s%s\n", pt->c.label, sid, *name ? ", name " : "", name,
		c->svc == SV_MODEM ? "modem" : c->svc == SV_DIAL ? "dial " : c->svc == SV_EXEC ? "exec " : "pty ",
		c->svc == SV_DIAL || c->svc == SV_EXEC ? v->arg : c->svc == SV_PTY ? c->label : "");
	return 1;
}

static void sess_close(void *ctx, int sid, int err)
{
	port *pt = (port *)ctx;
	if (!pt->ss[sid]) return;
	vlog("%s: session %d closed%s\n", pt->c.label, sid, err ? " (error)" : "");
	sess_free(pt->ss[sid]);
	pt->ss[sid] = NULL;
}

static void sess_data(void *ctx, int sid, const uint8_t *d, int n)
{
	chan *c = ((port *)ctx)->ss[sid];
	if (!c) return;
	if (c->svc == SV_MODEM)
	{
		for (int k = 0; k < n; k++) dial_tx(c, d[k], svc_now);
		return;
	}
	if (c->svc == SV_DIAL)
	{
		if (c->fd >= 0 && c->st == T_ONLINE)
			for (int k = 0; k < n; k++) tn_tx(c, d[k]);
		return;
	}
	if (!c->slave) return;
	if (n > PTYQ - c->ptyq_len) n = PTYQ - c->ptyq_len;
	memcpy(c->ptyq + c->ptyq_len, d, n);
	c->ptyq_len += n;
}

static void sess_reset(void *ctx, int sid)
{
	chan *c = ((port *)ctx)->ss[sid];
	if (c) c->coreq_len = 0;
}

// Credits follow the free queue toward the peer; with nobody on a pty
// slave the data is dropped, as on a plain raw line.
static int sess_space(void *ctx, int sid)
{
	chan *c = ((port *)ctx)->ss[sid];
	if (!c) return 0;
	if (c->svc == SV_MODEM || c->svc == SV_DIAL)
	{
		// telnet doubles IAC and CR at worst; command mode echoes
		int n = (NETQ - c->netq_len) / 2;
		int e = COREQ - c->coreq_len;
		return n < e ? n : e;
	}
	return c->slave ? PTYQ - c->ptyq_len : PTYQ;
}

static void sess_brk(void *ctx, int sid)
{
	chan *c = ((port *)ctx)->ss[sid];
	if (!c) return;
	vlog("%s: break\n", c->label);
	chan_break(c);
}

static void sess_link(void *ctx, int up)
{
	vlog("%s: sessions %s\n", ((port *)ctx)->c.label, up ? "enabled" : "down");
}

// Out of SSU mode. disable: vt-netd's own choice, so the terminal is told
// (DISABLE) rather than left in session mode.
static void ssu_leave(port *pt, const char *why, int disable, uint64_t now)
{
	if (!pt->eng) return;
	if (disable && ssu_disable(pt->eng))
	{
		pt->dis_t = now ? now : 1;
		pt->ndis = 0;
	}
	// Replies still queued (the REPORT for DISABLE) go out as plain data.
	uint8_t b[256];
	for (int n; (n = ssu_output(pt->eng, b, sizeof b)) > 0;) core_put(&pt->c, b, n);
	for (int k = 1; k <= SSU_MAX; k++)
		if (pt->ss[k])
		{
			sess_free(pt->ss[k]);
			pt->ss[k] = NULL;
		}
	delete pt->eng;
	pt->eng = NULL;
	pt->ssu_live = 0;
	pt->xoff = 0;
	vlog("%s: TD/SMP off (%s)\n", pt->c.label, why);
}

// The terminal's REPORT to our DISABLE (DC4 = / .. FS) is not data.
static int dis_byte(port *pt, uint8_t b, uint64_t now)
{
	if (!pt->dis_t) return 0;
	if (now - pt->dis_t > DSR_MS) { pt->dis_t = 0; return 0; }
	if (!pt->ndis && b != SSU_DC4) return 0;
	if (++pt->ndis >= 6 || b == SSU_FS) pt->dis_t = 0;
	return 1;
}

static void ssu_enter(port *pt, uint64_t now)
{
	static const ssu_ops ops = { NULL, sess_data, sess_open, sess_close, sess_reset, sess_brk, sess_link, sess_space };
	ssu_ops o = ops;
	o.ctx = pt;
	pt->eng = new ssu;
	ssu_init(pt->eng, model_vt5() ? &ssu_vt520 : &ssu_vt420, &o);
	pt->ssu_live = 0;
	pt->ssu_t = now;
	pt->dsr_t = 0;
	pt->dsr_want = 0;
	vlog("%s: TD/SMP (%s)\n", pt->c.label, pt->eng->d->name);
}

// One byte from the core to a plain raw line's pty and TCP client.
static void raw_emit(chan *p, uint8_t b)
{
	if (p->slave && p->ptyq_len < PTYQ) p->ptyq[p->ptyq_len++] = b;
	if (p->fd >= 0) net_put(p, &b, 1);
}

// Held bytes: 2 for a whole PROBE start (DC4 ! @, or DC4 ! A / B answering
// ours) or DSR 85 answer (CSI ? Ps [; Ps] n), 1 while they may still become
// one, 0 if not.
static int hold_match(const uint8_t *h, int n, int dsr)
{
	if (h[0] == SSU_DC4)
	{
		if (n > 1 && h[1] != '!') return 0;
		if (n > 2 && (h[2] < '@' || h[2] > 'B')) return 0;
		return n == 3 ? 2 : 1;
	}
	if (!dsr) return 0;
	int k = 1;
	if (h[0] == 0x1B)
	{
		if (n < 2) return 1;
		if (h[1] != '[') return 0;
		k = 2;
	}
	else if (h[0] != 0x9B) return 0;
	if (n == k) return 1;
	if (h[k++] != '?') return 0;
	for (int f = k; k < n; k++)
	{
		if (h[k] == 'n') return k == n - 1 && k > f ? 2 : 0;
		if (!isdigit(h[k]) && h[k] != ';') return 0;
	}
	return n < 16 ? 1 : 0;
}

static void hold_flush(chan *p, port *pt)
{
	for (int k = 0; k < pt->nhold; k++) raw_emit(p, pt->hold[k]);
	pt->nhold = 0;
}

// A byte from the core on a raw line: session traffic, or plain data that
// is watched for the terminal's PROBE and the DSR 85 answer.
static void raw_byte(port *pt, uint8_t b, uint64_t now)
{
	chan *p = &pt->c;
	if (pt->eng) { ssu_input(pt->eng, &b, 1, now); return; }
	if (!ssu_allowed(p)) { raw_emit(p, b); return; }
	int dsr = pt->dsr_t && now - pt->dsr_t < DSR_MS;
	if (!pt->nhold && b != SSU_DC4 && !(dsr && (b == 0x1B || b == 0x9B))) { raw_emit(p, b); return; }
	if (!pt->nhold) pt->hold_t = now;
	pt->hold[pt->nhold++] = b;
	int m = hold_match(pt->hold, pt->nhold, dsr);
	if (m == 1) return;
	if (m == 0)
	{
		// Data after all; the last byte may start another.
		pt->nhold--;
		hold_flush(p, pt);
		raw_byte(pt, b, now);
		return;
	}
	int n = pt->nhold;
	pt->nhold = 0;
	if (pt->hold[0] == SSU_DC4)
	{
		ssu_enter(pt, now);
		ssu_input(pt->eng, pt->hold, n, now);
		return;
	}
	// DSR 85 answer: 80/81 TD/SMP on this line, 83 one session. 87 is both
	// "sessions on other lines" and "TD/SMP set up, not enabled": probe
	// inside APC, which a terminal without TD/SMP discards. Only its
	// answer starts SSU mode, so plain data keeps flowing.
	pt->dsr_t = 0;
	const uint8_t *q = (const uint8_t *)memchr(pt->hold, '?', n) + 1;
	int v = 0;
	while (isdigit(*q)) v = v * 10 + *q++ - '0';
	vlog("%s: session status %d\n", p->label, v);
	if (v == 80 || v == 81)
	{
		ssu_enter(pt, now);
		ssu_probe(pt->eng, now);
	}
	else if (v == 87)
		core_puts(p, "\x1b_\x14!@AB\x1c\x1b\\");
}

// Sessions of a line in SSU mode: ptys, data into the engine, retries.
static void ssu_service(port *pt, uint64_t now)
{
	ssu *e = pt->eng;
	if (e->link != SSU_L_OFF) pt->ssu_live = 1;
	if (e->link == SSU_L_OFF && (pt->ssu_live || now - pt->ssu_t >= SSU_UP_MS))
	{
		ssu_leave(pt, pt->ssu_live ? "disabled" : "no answer", 0, now);
		return;
	}
	for (int sid = 1; sid <= SSU_MAX; sid++)
	{
		chan *c = pt->ss[sid];
		if (!c) continue;
		sess_geom(pt, sid, c);
		if (c->svc == SV_PTY || c->svc == SV_EXEC)
		{
			if (c->pfd < 0)
			{
				pty_open(c, -1, now);
				pty_winsz(c);
				if (c->pfd >= 0 && c->svc == SV_EXEC) sess_spawn(c, c->cmd);
			}
			pty_winsz(c);
			pty_watch(c);
			if (c->pid > 0 && waitpid(c->pid, NULL, WNOHANG) == c->pid)
			{
				vlog("%s: exec ended\n", c->label);
				c->pid = 0;
				c->exit_t = now ? now : 1;
			}
			if (!c->exit_t) pty_io(c, 0);
			else if (c->pfd >= 0 && COREQ - c->coreq_len >= 1024)
			{
				// what the command wrote before it ended
				uint8_t buf[1024];
				ssize_t r = read(c->pfd, buf, sizeof buf);
				if (r > 0) core_put(c, buf, (int)r);
			}
		}
		else
		{
			if (c->st >= T_DNS && c->st <= T_TLS) conn_step(c, now);
			if (c->svc == SV_MODEM) dial_tick(c, now);
			ssh_step(c, now);
			net_io(c);
			if (c->svc == SV_DIAL && c->fd < 0 && !c->dns && !c->exit_t) c->exit_t = now ? now : 1;
		}
		if (c->coreq_len)
		{
			int n = ssu_write(e, sid, c->coreq, c->coreq_len);
			memmove(c->coreq, c->coreq + n, c->coreq_len - n);
			c->coreq_len -= n;
		}
		// The peer is gone: the session ends once its last output is sent.
		if (c->exit_t && ((!c->coreq_len && e->s[sid].txq.empty()) || now - c->exit_t >= 2000))
		{
			vlog("%s: session %d ended by the host side\n", pt->c.label, sid);
			ssu_close(e, sid, 0, now);
			sess_free(c);
			pt->ss[sid] = NULL;
		}
	}
	ssu_poll(e, now);
	pt->xoff = e->xoff;
}

// ---- ring ----

#define PW(p, o) w[VTN_W_PORT(p) + (o)]

static void port_free(port *pt)
{
	chan *p = &pt->c;
	ssu_leave(pt, "port closed", 0, 0);
	conn_close(p);
	listen_close(p);
	pty_close(p);
	memset(pt, 0, sizeof *pt);
	p->fd = p->lfd = p->pfd = -1;
	modem_defaults(p);
}

// ports[] starts zeroed, and fd 0 is not ours
static void ports_init(void)
{
	if (inited) return;
	for (int i = 0; i < VTN_MAXPORTS; i++)
	{
		ports[i].c.fd = ports[i].c.lfd = ports[i].c.pfd = -1;
		port_free(&ports[i]);
	}
	inited = 1;
}

void vt_net_reset(void)
{
	ports_init();
	for (int i = 0; i < VTN_MAXPORTS; i++) port_free(&ports[i]);
	active = 0;
	cur_epoch = -1;
}

static int geometry(volatile uint64_t *w, int *n, uint32_t *s)
{
	uint64_t l = w[VTN_W_LAYOUT];
	*n = (int)((w[VTN_W_CORE] >> 8) & 0xFF);
	int code = (int)((l >> 8) & 3);
	*s = VTN_RING_SIZE(code);
	return (l & 0xFF) == VTN_LAYOUT && code < 3 && *n <= VTN_MAXPORTS &&
		VTN_RINGS + 2 * *s * (uint32_t)*n <= VTN_SIZE;
}

int vt_net_valid(volatile uint64_t *w)
{
	int n;
	uint32_t s;
	return w[VTN_W_MAGIC] == VTN_MAGIC && (w[VTN_W_CORE] & 0xFF) && geometry(w, &n, &s);
}

void vt_net_purge(volatile uint64_t *w)
{
	if ((uint32_t)(w[VTN_W_ANSWER] >> 32) == VTN_ID) w[VTN_W_ANSWER] = 0;
	if (w[VTN_W_MAGIC] == VTN_MAGIC) w[VTN_W_MAGIC] = 0;
	__sync_synchronize();
}

// Lines in TD/SMP: DISABLE into the RX ring, so the terminals do not stay
// in session mode; wait up to 500 ms for the core to take it.
static void ssu_stop(volatile uint64_t *w)
{
	if (!active || !vt_net_valid(w)) return;
	volatile uint8_t *ring = (volatile uint8_t *)w;
	const uint32_t S = cur_s;
	int any = 0;
	for (int i = 0; i < cur_n; i++)
	{
		port *pt = &ports[i];
		if (!pt->eng || !ssu_disable(pt->eng)) continue;
		uint8_t b[64];
		int n = ssu_output(pt->eng, b, sizeof b);
		uint32_t rx_rd = (uint32_t)PW(i, VTN_P_RXRD);
		if (n <= 0 || pt->rx_wr - rx_rd > S - (uint32_t)n) continue;
		for (int k = 0; k < n; k++) ring[VTN_RX_OFF(i, S) + ((pt->rx_wr + k) & (S - 1))] = b[k];
		pt->rx_wr += n;
		__sync_synchronize();
		PW(i, VTN_P_RXWR) = pt->rx_wr;
		vlog("%s: TD/SMP off (exit)\n", pt->c.label);
		any = 1;
	}
	for (int t = 0; any && t < 500; t++)
	{
		any = 0;
		for (int i = 0; i < cur_n; i++)
			if (ports[i].eng && (uint32_t)PW(i, VTN_P_RXRD) != ports[i].rx_wr) any = 1;
		struct timespec ts = { 0, 1000000L };
		if (any) nanosleep(&ts, NULL);
	}
}

void vt_net_stop(volatile uint64_t *w)
{
	ssu_stop(w);
	vt_net_reset();
	if ((uint32_t)(w[VTN_W_ANSWER] >> 32) == VTN_ID) w[VTN_W_ANSWER] = 0;
	__sync_synchronize();
}

static void read_label(volatile uint64_t *w, int i, char *out)
{
	uint64_t v = PW(i, VTN_P_LABEL);
	char b[9];
	memcpy(b, (const void *)&v, 8);
	b[8] = 0;
	int ok = b[0] && b[0] != '.';
	for (char *c = b; *c && ok; c++)
		ok = isalnum((unsigned char)*c) || *c == '-' || *c == '_' || *c == '.';
	if (ok) snprintf(out, 16, "%s", b);
	else snprintf(out, 16, "port%d", i);
}

// A new epoch (or the first one seen): hang up, resync, answer.
static void new_session(volatile uint64_t *w, int epoch, int n, uint32_t s)
{
	for (int i = 0; i < VTN_MAXPORTS; i++)
	{
		port *pt = &ports[i];
		chan *p = &pt->c;
		if (i >= n) { port_free(pt); continue; }
		ssu_leave(pt, "new epoch", 0, 0);
		pt->nhold = 0;
		pt->t_xoff = 0;
		pt->dsr_t = 0;
		pt->dsr_want = 1;
		// listeners and ptys stay while the port's mode and label do
		conn_close(p);
		modem_defaults(p);
		p->llen = 0;
		p->last[0] = 0;
		p->err[0] = 0;
		p->coreq_len = p->ptyq_len = 0;
		pt->xoff = 0;
		set_state(p, idle_state(p));
		pt->tx_rd = (uint32_t)PW(i, VTN_P_TXWR);
		pt->rx_wr = pt->rate_rd = (uint32_t)PW(i, VTN_P_RXRD);
		pt->win = 16;
		PW(i, VTN_P_TXRD) = pt->tx_rd;
		PW(i, VTN_P_RXWR) = pt->rx_wr;
		PW(i, VTN_P_CTLI) = 0;
		PW(i, VTN_P_STATE) = 0;
		PW(i, VTN_P_LISTEN) = 0;
		PW(i, VTN_P_TTYPE) = 0;
		PW(i, VTN_P_NAWS) = 0;
		pt->last5 = pt->last10 = pt->last11 = pt->last12 = pt->last13 = 0;
		uint64_t co = PW(i, VTN_P_CTLO);
		pt->brk_out_seen = (uint8_t)(co >> 8);
		p->brk_in = 0;
		pt->dtr = co & VTN_CO_DTR;
	}
	uint64_t mw = w[VTN_W_MODEL];
	memcpy(model, (const void *)&mw, 8);
	model[8] = 0;
	uint64_t h = w[VTN_W_CORE];
	char tag[5];
	uint32_t t = (uint32_t)(h >> 32);
	memcpy(tag, &t, 4);
	tag[4] = 0;
	for (int k = 0; k < 4; k++) if (!isprint((unsigned char)tag[k])) tag[k] = '?';
	active = 1;
	cur_epoch = epoch;
	cur_n = n;
	cur_s = s;
	__sync_synchronize();
	w[VTN_W_ANSWER] = ((uint64_t)VTN_ID << 32) | (uint64_t)epoch;
	vlog("ring up: core %s, model %s, epoch %d, %d ports, %u-byte rings\n", tag, model, epoch, n, (unsigned)s);
}

static void port_service(int i, volatile uint64_t *w, uint64_t now)
{
	port *pt = &ports[i];
	chan *p = &pt->c;
	volatile uint8_t *ring = (volatile uint8_t *)w;
	const uint32_t S = cur_s;

	uint64_t mw = PW(i, VTN_P_MODE);
	int mode = (int)(mw & 7);
	if (mode > VTN_M_RAW) mode = VTN_M_OFF;
	uint64_t g = PW(i, VTN_P_GEOM);
	p->cols = (int)(g & 0xFFFF);
	p->rows = (int)((g >> 16) & 0xFFFF);
	if (!p->cols) p->cols = 80;
	if (!p->rows) p->rows = 24;
	p->noscr = (g & VTN_G_NOSCREEN) != 0;
	for (int sid = 1; sid <= SSU_MAX; sid++)
	{
		uint32_t sg = (uint32_t)(PW(i, VTN_P_SGEOM + (sid - 1) / 2) >> (32 * ((sid - 1) & 1)));
		pt->sg_c[sid] = sg & 0xFFFF;
		pt->sg_r[sid] = sg >> 16;
	}
	read_label(w, i, p->label);

	if (mode != p->mode)
	{
		static const char *names[] = { "off", "dial-out", "answer", "raw" };
		vlog("%s: %s\n", p->label, names[mode]);
		conn_close(p);
		listen_close(p);
		if (mode != VTN_M_RAW) pty_close(p);
		p->coreq_len = 0;
		ssu_leave(pt, "mode change", 1, now);
		pt->nhold = 0;
		pt->dsr_want = mode == VTN_M_RAW;
		pt->xoff = 0;
		p->mode = mode;
		modem_defaults(p);
		p->llen = 0;
		set_state(p, idle_state(p));
	}
	p->raw_tcp = mode == VTN_M_RAW && (mw & VTN_M_RAW_TCP);

	int want_l = mode == VTN_M_ANSWER || p->raw_tcp || (mode == VTN_M_DIAL && p->s0 > 0);
	if (!want_l && p->lfd >= 0)
	{
		listen_close(p);
		if (p->inbound) hangup(p, VTN_RC_NONE);
	}
	else if (want_l && p->lfd < 0) listen_open(p, i, now);
	if (mode == VTN_M_RAW)
	{
		if (p->pfd >= 0 && strcmp(p->plabel, p->label))
		{
			pty_close(p);
			ssu_leave(pt, "label change", 1, now);
		}
		if (p->pfd < 0) pty_open(p, i, now);
		pty_winsz(p);
	}

	// control lines from the core
	uint64_t co = PW(i, VTN_P_CTLO);
	int dtr = co & VTN_CO_DTR;
	if (pt->dtr && !dtr)
	{
		if (mode == VTN_M_DIAL && p->st >= T_DNS && p->st <= T_ESCAPED)
		{
			if (p->amp_d == 2) hangup(p, VTN_RC_NOCARRIER);
			else if (p->amp_d == 1 && p->st == T_ONLINE) { set_state(p, T_ESCAPED); result(p, VTN_RC_OK); }
		}
		else if (mode == VTN_M_ANSWER && p->fd >= 0)
		{
			vlog("%s: DTR dropped, hanging up\n", p->label);
			hangup(p, VTN_RC_NOCARRIER);
		}
		ssu_leave(pt, "DTR dropped", 0, now);
	}
	if (!pt->dtr && dtr) pt->dsr_want = 1;
	pt->dtr = dtr;
	uint8_t brk = (uint8_t)(co >> 8);
	if (brk != pt->brk_out_seen)
	{
		if ((p->st == T_ONLINE || p->st == T_ESCAPED) && p->telnet)
			for (uint8_t k = pt->brk_out_seen; k != brk && p->netq_len < NETQ - 2; k++) tn_iac(p, BRK);
		else if (mode == VTN_M_RAW && !pt->eng)
			for (uint8_t k = pt->brk_out_seen; k != brk; k++) chan_break(p);
		pt->brk_out_seen = brk;
	}

	if (p->lfd >= 0 && (p->lrev & POLLIN)) accept_in(p, now);
	if (mode == VTN_M_DIAL)
	{
		conn_step(p, now);
		ring_step(p, now);
	}
	pty_watch(p);

	// core -> network / pty; only command mode answers into coreq, which
	// stays full while RX is stopped
	flow_update(pt, mode);
	if (pt->eng)
	{
		// Bare DC1/DC3 are the link's flow control, for every session.
		pt->fc = 1;
		pt->ixany = 0;
		pt->c_stop = DC3;
		pt->c_start = DC1;
		pt->xoff = pt->eng->xoff;
	}
	uint32_t tx_wr = (uint32_t)PW(i, VTN_P_TXWR);
	if (tx_wr - pt->tx_rd > S) pt->tx_rd = tx_wr;
	if (pt->tx_rd != tx_wr)
	{
		__sync_synchronize();
		// A line with sessions always drains: commands must get through.
		while (pt->tx_rd != tx_wr && (pt->eng || (p->netq_len < NETQ - 4 && p->ptyq_len < PTYQ &&
			(mode != VTN_M_DIAL || p->st == T_ONLINE || p->coreq_len < COREQ - 64))))
		{
			uint8_t b = ring[VTN_TX_OFF(i, S) + (pt->tx_rd & (S - 1))];
			pt->tx_rd++;
			if (mode == VTN_M_RAW && !pt->eng && (b == DC1 || b == DC3))
			{
				// XON while running: the terminal restarted
				if (b == DC1 && !pt->t_xoff) pt->dsr_want = 1;
				pt->t_xoff = b == DC3;
			}
			if (!pt->eng && flow_byte(pt, b)) continue;
			if (!pt->eng && dis_byte(pt, b, now)) continue;
			if (mode == VTN_M_DIAL) dial_tx(p, b, now);
			else if (mode == VTN_M_ANSWER)
			{
				if (p->st == T_ONLINE) tn_tx(p, b);
			}
			else if (mode == VTN_M_RAW) raw_byte(pt, b, now);
		}
		// Stalled behind a full queue: the XON waiting in the ring still
		// restarts RX (the bytes are taken again later, to the same state).
		if (pt->xoff && !pt->eng)
			for (uint32_t k = pt->tx_rd; k != tx_wr; k++) flow_byte(pt, ring[VTN_TX_OFF(i, S) + (k & (S - 1))]);
		__sync_synchronize();
		PW(i, VTN_P_TXRD) = pt->tx_rd;
	}

	if (mode == VTN_M_DIAL) dial_tick(p, now);
	ssh_step(p, now);
	net_io(p);
	// Under XON/XOFF a raw line's pty is read only while the queue holds
	// less than the RX window, and the slave is stopped while the core
	// says XOFF or the pty already holds a window: a local writer then
	// blocks, as on a UART, instead of running ahead of the terminal.
	int win = rx_window ? rx_window : pt->win;
	int gate = mode == VTN_M_RAW && !pt->eng && pt->fc ? (win < 16 ? 16 : win > 1024 ? 1024 : win) : 0;
	pty_io(p, gate);
	pty_hold(p, gate && p->slave && (pt->xoff || pty_inq(p) >= gate));

	if (pt->eng) ssu_service(pt, now);
	if (mode == VTN_M_RAW && !pt->eng)
	{
		if (pt->nhold && now - pt->hold_t >= HOLD_MS) hold_flush(p, pt);
		if (pt->dsr_t && now - pt->dsr_t >= DSR_MS) pt->dsr_t = 0;
		if (pt->dsr_want && model_vt5() && ssu_allowed(p) && now - pt->dsr_last >= DSR_GAP)
		{
			// Session status: a VT520 set up for sessions answers 87.
			core_puts(p, "\x1b[?85n");
			pt->dsr_t = pt->dsr_last = now ? now : 1;
			pt->dsr_want = 0;
		}
	}

	// staged bytes -> core
	uint32_t rx_rd = (uint32_t)PW(i, VTN_P_RXRD);
	if (pt->rx_wr - rx_rd > S) pt->rx_wr = rx_rd;
	int room = (int)(S - (pt->rx_wr - rx_rd));
	// Under XON/XOFF the ring holds at most a window, so the terminal's
	// XOFF stops the line within about that many bytes, as a host UART's
	// FIFO would, and nothing more is put in until XON.  The window is
	// 4 ms of what the line takes (16-128 bytes) or --rx-window.
	if (now - pt->rate_t >= 16)
	{
		int w4 = (int)((uint64_t)(rx_rd - pt->rate_rd) * 4 / (now - pt->rate_t));
		pt->win = w4 < 16 ? 16 : w4 > 128 ? 128 : w4;
		pt->rate_rd = rx_rd;
		pt->rate_t = now;
	}
	win = rx_window ? rx_window : pt->win;
	if (pt->fc) room = pt->xoff ? 0 : (win < (int)S ? win : (int)S) - (int)(pt->rx_wr - rx_rd);
	uint8_t sbuf[1024];
	const uint8_t *src = p->coreq;
	int n;
	if (pt->eng)
	{
		// Session output, round-robin, within the same gate.
		n = room > 0 ? ssu_output(pt->eng, sbuf, room < (int)sizeof sbuf ? room : (int)sizeof sbuf) : 0;
		src = sbuf;
	}
	else n = p->coreq_len < room ? p->coreq_len : room;
	if (n > 0)
	{
		for (int k = 0; k < n; k++) ring[VTN_RX_OFF(i, S) + ((pt->rx_wr + k) & (S - 1))] = src[k];
		if (!pt->eng)
		{
			memmove(p->coreq, p->coreq + n, p->coreq_len - n);
			p->coreq_len -= n;
		}
		pt->rx_wr += n;
		__sync_synchronize();
		PW(i, VTN_P_RXWR) = pt->rx_wr;
	}

	// status words
	int conn = p->fd >= 0 && (p->st == T_ONLINE || p->st == T_ESCAPED);
	uint64_t ci = 0;
	if (mode)
	{
		ci = VTN_CI_CTS | ((uint64_t)p->brk_in << 8);
		if (mode == VTN_M_DIAL)
		{
			ci |= VTN_CI_DSR;
			if (conn || !p->amp_c) ci |= VTN_CI_DCD;
			if (p->st == T_RING && now - p->ring_t < RI_MS) ci |= VTN_CI_RI;
		}
		else if (mode == VTN_M_ANSWER) { if (conn) ci |= VTN_CI_DCD | VTN_CI_DSR; }
		else
		{
			ci |= VTN_CI_DSR;
			if (p->slave || p->fd >= 0 || pt->eng) ci |= VTN_CI_DCD;
		}
	}
	if (ci != pt->last5) PW(i, VTN_P_CTLI) = pt->last5 = ci;

	uint64_t ev = 0;
	if (mode)
	{
		static const uint8_t vs[] = { VTN_ST_OFF, VTN_ST_COMMAND, VTN_ST_DIALING, VTN_ST_DIALING, VTN_ST_DIALING,
			VTN_ST_ONLINE, VTN_ST_ESCAPED, VTN_ST_LISTENING, VTN_ST_RINGING, VTN_ST_RAW };
		ev = vs[p->st] | ((uint64_t)(p->ev_rc & 0xFF) << 8) | ((uint64_t)(p->ev_seq & 0xFFFF) << 16) |
			((uint64_t)(conn && p->ssl) << 32) | ((uint64_t)(conn && p->telnet) << 33);
	}
	if (ev != pt->last10) PW(i, VTN_P_STATE) = pt->last10 = ev;
	uint64_t lp = p->lfd >= 0 ? (uint64_t)p->lport : 0;
	if (lp != pt->last11) PW(i, VTN_P_LISTEN) = pt->last11 = lp;
	uint64_t tt = 0;
	memcpy(&tt, p->peer_tt, 8);
	if (tt != pt->last12) PW(i, VTN_P_TTYPE) = pt->last12 = tt;
	uint64_t nw = (uint64_t)(p->peer_c & 0xFFFF) | ((uint64_t)(p->peer_r & 0xFFFF) << 16);
	if (nw != pt->last13) PW(i, VTN_P_NAWS) = pt->last13 = nw;
}

int vt_net_service(volatile uint64_t *w, uint64_t now_ms)
{
	ports_init();
	svc_now = now_ms;
	reap_poll();
	if (!vt_net_valid(w))
	{
		if (active)
		{
			vlog("ring gone\n");
			vt_net_reset();
		}
		return 0;
	}
	int n;
	uint32_t s;
	geometry(w, &n, &s);
	int epoch = (int)(w[VTN_W_CORE] & 0xFF);
	if (!active || epoch != cur_epoch || n != cur_n || s != cur_s) new_session(w, epoch, n, s);

	// one poll for every socket and pty
	struct pollfd pf[VTN_MAXPORTS * (3 + 2 * SSU_MAX)];
	short *rev[VTN_MAXPORTS * (3 + 2 * SSU_MAX)];
	int np = 0;
	for (int i = 0; i < n; i++)
	{
		chan *p = &ports[i].c;
		p->lrev = p->frev = 0;
		if (p->lfd >= 0) { pf[np] = (struct pollfd){ p->lfd, POLLIN, 0 }; rev[np++] = &p->lrev; }
		if (p->fd >= 0 && p->st != T_TCP)
		{
			pf[np] = (struct pollfd){ p->fd, (short)(POLLIN | (p->netq_len ? POLLOUT : 0)), 0 };
			rev[np++] = &p->frev;
		}
		if (p->pfd >= 0) { pf[np] = (struct pollfd){ p->pfd, POLLIN, 0 }; rev[np++] = &p->prev; }
		for (int k = 1; k <= SSU_MAX; k++)
		{
			chan *c = ports[i].ss[k];
			if (!c) continue;
			c->prev = c->frev = 0;
			if (c->pfd >= 0) { pf[np] = (struct pollfd){ c->pfd, POLLIN, 0 }; rev[np++] = &c->prev; }
			if (c->fd >= 0 && c->st != T_TCP)
			{
				pf[np] = (struct pollfd){ c->fd, (short)(POLLIN | (c->netq_len ? POLLOUT : 0)), 0 };
				rev[np++] = &c->frev;
			}
		}
	}
	if (np && poll(pf, np, 0) >= 0)
		for (int k = 0; k < np; k++) *rev[k] = pf[k].revents;

	for (int i = 0; i < n; i++) port_service(i, w, now_ms);
	w[VTN_W_BEAT] = ++beat;
	return 1;
}
