// vt-netd: serves the MiSTer serial-bridge ring (docs/vt-net-protocol.md)
// from the HPS, outside Main. Any core that writes the ring header gets
// the bridge; no core name is checked.
//
// Copyright (C) 2026 the DEC_VT MiSTer core authors. GPL-3.0-or-later.

#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <errno.h>
#include <getopt.h>
#include <fcntl.h>
#include <signal.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>

#include "vt_net.h"

// FPGA manager status register: mode field 4 = user mode (configured).
#define FPGAMGR_BASE  0xFF706000UL
#define FPGAMGR_MODE  0x7u
#define FPGAMGR_USER  0x4u

#define POLL_US       1000      // ring up
#define IDLE_US       20000     // no ring

static volatile sig_atomic_t quit;
static int use_syslog, verbose;

static void vlogf(int prio, const char *fmt, va_list ap)
{
	if (use_syslog) { vsyslog(prio, fmt, ap); return; }
	struct timespec ts;
	clock_gettime(CLOCK_REALTIME, &ts);
	struct tm tm;
	localtime_r(&ts.tv_sec, &tm);
	fprintf(stderr, "%02d:%02d:%02d.%03ld vt-netd: ", tm.tm_hour, tm.tm_min, tm.tm_sec, ts.tv_nsec / 1000000);
	vfprintf(stderr, fmt, ap);
}

static void say(int prio, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void say(int prio, const char *fmt, ...)
{
	if (prio == LOG_DEBUG && !verbose) return;
	va_list ap;
	va_start(ap, fmt);
	vlogf(prio, fmt, ap);
	va_end(ap);
}

static void net_log(const char *fmt, va_list ap) { vlogf(LOG_INFO, fmt, ap); }

static void on_signal(int) { quit = 1; }

static uint64_t now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static double cpu_s(void)
{
	struct rusage ru;
	getrusage(RUSAGE_SELF, &ru);
	return ru.ru_utime.tv_sec + ru.ru_stime.tv_sec + (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6;
}

static void *map(const char *path, unsigned long base, size_t size, int file)
{
	int fd = open(path, file ? O_RDWR | O_CREAT : O_RDWR | O_SYNC | O_CLOEXEC, 0644);
	if (fd < 0) { say(LOG_ERR, "%s: %s\n", path, strerror(errno)); return NULL; }
	if (file)
	{
		struct stat st;
		if (!fstat(fd, &st) && (size_t)st.st_size < size && ftruncate(fd, size))
		{
			say(LOG_ERR, "%s: %s\n", path, strerror(errno));
			close(fd);
			return NULL;
		}
	}
	void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, file ? 0 : base);
	close(fd);
	if (p == MAP_FAILED) { say(LOG_ERR, "mmap %s 0x%lX: %s\n", path, base, strerror(errno)); return NULL; }
	return p;
}

// For log lines only; Main writes it at each load of a core with a UART.
static void core_name(char *b, int n)
{
	b[0] = 0;
	FILE *f = fopen("/tmp/CORENAME", "r");
	if (!f) return;
	if (!fgets(b, n, f)) b[0] = 0;
	fclose(f);
	b[strcspn(b, "\r\n")] = 0;
}

static int lock_pidfile(const char *path)
{
	int fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
	if (fd < 0) { say(LOG_ERR, "%s: %s\n", path, strerror(errno)); return -1; }
	if (flock(fd, LOCK_EX | LOCK_NB))
	{
		say(LOG_ERR, "already running (%s locked)\n", path);
		close(fd);
		return -1;
	}
	char b[16];
	int n = snprintf(b, sizeof b, "%d\n", (int)getpid());
	if (ftruncate(fd, 0) || write(fd, b, n) != n) say(LOG_WARNING, "%s: %s\n", path, strerror(errno));
	return fd;
}

static void usage(const char *me)
{
	fprintf(stderr,
		"usage: %s [-f] [-v] [-p PIDFILE] [-c CAFILE] [-m FILE] [--bind ADDR] [--port-base N] [--pty-dir DIR] [--rx-window N]\n"
		"       [--ssu=auto|off] [--ssu-off LABEL]... [--ssu-service NAME=TARGET]... [--ssh PATH] [--ssh-term NAME]\n"
		"  -f         stay in the foreground, log to stderr (default: daemon, syslog)\n"
		"  -v         verbose: core changes, CPU use every minute\n"
		"  -p PIDFILE pid file and single-instance lock (default /tmp/vt-netd.pid)\n"
		"  -c CAFILE  CA bundle for TLS (default: the system bundles)\n"
		"  -m FILE    serve a ring in FILE instead of DDR3 at 0x%lX (testing)\n"
		"  -b, --bind ADDR       listen address for answer, raw and S0 ports (default 0.0.0.0)\n"
		"  -P, --port-base N     port p listens on TCP N + p (default 2300)\n"
		"  -t, --pty-dir DIR     raw-mode pty links (default /run/mister-serial)\n"
		"  -w, --rx-window N     RX ring bytes per port under XON/XOFF, 16-4096\n"
		"                        (default: 4 ms of the line, 16-128)\n"
		"  --ssu=auto|off        TD/SMP sessions on raw lines, one pty each (default auto)\n"
		"  --ssu-off LABEL       no TD/SMP on that line (up to 8)\n"
		"  --ssu-service NAME=TARGET  session name NAME (* = no name) opens TARGET: pty, modem,\n"
		"                        exec:CMD, ssh:[user@]host[:port] or a dial string such as host:port (up to 16)\n"
		"  --ssh PATH            ssh client for ATD ssh:host (default ssh, from PATH)\n"
		"  --ssh-term NAME       TERM for ssh (default vt220; model = the terminal's, e.g. vt520)\n",
		me, VTN_BASE);
}

int main(int argc, char **argv)
{
	int fg = 0, ssu = 1;
	const char *pidfile = "/tmp/vt-netd.pid", *ring_file = NULL, *ca = NULL;
	static const struct option lo[] = {
		{ "bind", required_argument, NULL, 'b' },
		{ "port-base", required_argument, NULL, 'P' },
		{ "pty-dir", required_argument, NULL, 't' },
		{ "rx-window", required_argument, NULL, 'w' },
		{ "ssu", required_argument, NULL, 'S' },
		{ "ssu-off", required_argument, NULL, 'O' },
		{ "ssu-service", required_argument, NULL, 'V' },
		{ "ssh", required_argument, NULL, 'H' },
		{ "ssh-term", required_argument, NULL, 'T' },
		{ "help", no_argument, NULL, 'h' },
		{ NULL, 0, NULL, 0 }
	};
	for (int c; (c = getopt_long(argc, argv, "fvp:c:m:b:P:t:w:h", lo, NULL)) != -1;)
	{
		switch (c)
		{
		case 'f': fg = 1; break;
		case 'v': verbose = 1; break;
		case 'p': pidfile = optarg; break;
		case 'c': ca = optarg; break;
		case 'm': ring_file = optarg; break;
		case 'b': vt_net_config(optarg, -1, NULL); break;
		case 'P':
		{
			char *e;
			long v = strtol(optarg, &e, 10);
			if (*e || v < 1 || v > 65535) { usage(argv[0]); return 2; }
			vt_net_config(NULL, (int)v, NULL);
			break;
		}
		case 't': vt_net_config(NULL, -1, optarg); break;
		case 'w':
		{
			char *e;
			long v = strtol(optarg, &e, 10);
			if (*e || v < 16 || v > 4096) { usage(argv[0]); return 2; }
			vt_net_rx_window((int)v);
			break;
		}
		case 'S':
			if (!strcmp(optarg, "auto")) ssu = 1;
			else if (!strcmp(optarg, "off")) ssu = 0;
			else { usage(argv[0]); return 2; }
			break;
		case 'O':
			if (vt_net_ssu_off(optarg)) { usage(argv[0]); return 2; }
			break;
		case 'V':
			if (vt_net_ssu_service(optarg)) { fprintf(stderr, "bad --ssu-service %s\n", optarg); return 2; }
			break;
		case 'H': vt_net_ssh(optarg); break;
		case 'T':
			if (vt_net_ssh_term(optarg)) { fprintf(stderr, "bad --ssh-term %s\n", optarg); return 2; }
			break;
		default: usage(argv[0]); return c == 'h' ? 0 : 2;
		}
	}
	if (optind != argc) { usage(argv[0]); return 2; }
	vt_net_ssu(ssu);

	if (!fg)
	{
		if (daemon(0, 0)) { perror("daemon"); return 1; }
		use_syslog = 1;
		openlog("vt-netd", LOG_PID, LOG_DAEMON);
	}
	vt_net_set_log(net_log);
	if (ca) vt_net_ca_file(ca);

	int pidfd = lock_pidfile(pidfile);
	if (pidfd < 0) return 1;

	volatile uint64_t *w = (volatile uint64_t *)map(ring_file ? ring_file : "/dev/mem", VTN_BASE, VTN_SIZE, ring_file != NULL);
	volatile uint32_t *fpga = NULL;
	if (w && !ring_file) fpga = (volatile uint32_t *)map("/dev/mem", FPGAMGR_BASE, 4096, 0);
	if (!w || (!ring_file && !fpga)) { unlink(pidfile); return 1; }

	struct sigaction sa;
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_signal;
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGHUP, &sa, NULL);
	signal(SIGPIPE, SIG_IGN);

	say(LOG_INFO, "started, ring %s 0x%lX\n", ring_file ? ring_file : "/dev/mem", ring_file ? 0UL : VTN_BASE);
	vt_net_purge(w);

	int up = 0, fpga_user = 1;
	uint64_t t0 = now_ms(), last_report = t0;
	double c0 = cpu_s();
	while (!quit)
	{
		// A core load reconfigures the FPGA. Drop the ring before the
		// new core runs, so its DDR3 is never written on a stale header.
		if (fpga)
		{
			int u = (fpga[0] & FPGAMGR_MODE) == FPGAMGR_USER;
			if (u != fpga_user)
			{
				say(LOG_DEBUG, "FPGA %s\n", u ? "configured" : "being configured");
				if (!u) { vt_net_purge(w); vt_net_reset(); }
				fpga_user = u;
			}
		}
		int live = fpga_user && vt_net_service(w, now_ms());
		if (live != up)
		{
			char n[64];
			core_name(n, sizeof n);
			if (!live) say(LOG_INFO, "ring down\n");
			else if (*n) say(LOG_INFO, "core %s\n", n);
			up = live;
		}

		uint64_t t = now_ms();
		if (verbose && t - last_report >= 60000)
		{
			double c = cpu_s();
			say(LOG_DEBUG, "CPU %.2f%% over %llu s\n", 100.0 * (c - c0) / ((t - last_report) / 1000.0),
				(unsigned long long)((t - last_report) / 1000));
			c0 = c;
			last_report = t;
		}

		struct timespec ts = { 0, (up ? POLL_US : IDLE_US) * 1000L };
		nanosleep(&ts, NULL);
	}

	// Hang up every port, remove the ptys and let the core see the bridge go.
	vt_net_stop(w);
	uint64_t t = now_ms();
	say(LOG_INFO, "exiting, CPU %.2f%% average over %llu s\n",
		t > t0 ? 100.0 * cpu_s() / ((t - t0) / 1000.0) : 0.0, (unsigned long long)((t - t0) / 1000));
	unlink(pidfile);
	close(pidfd);
	return 0;
}
