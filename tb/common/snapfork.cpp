// Restartable windows for long benches: at a window end the simulation
// forks.  The parent exits (the window's process ends); the child is the
// snapshot: it leaves the session, writes <dir>/snap_<ms>.pid and waits
// until <dir>/go_<ms> exists, then carries on with stdout in
// <dir>/run_<ms>.log.  One stopped copy lives in memory until resumed or
// killed (scripts/regress.sh); with SNAP_REUSE set it stays and starts a
// copy per go file (run_<ms>_<n>.log).  A resumed copy ends through
// snap_end, called after its final blocks: the model's teardown can block
// on state inherited from the fork.
#include "svdpi.h"
#include <csignal>
#include <cstdlib>
#include <cstdio>
#include <string>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static bool resumed;

extern "C" void snap_end()
{
	if (resumed) {
		fflush(nullptr);
		_exit(0);
	}
}

extern "C" void snap_fork(const char* dir, long long ms)
{
	std::string d(dir), go = d + "/go_" + std::to_string(ms);
	fflush(nullptr);
	pid_t p = fork();
	if (p < 0) {
		perror("snap_fork");
		return;
	}
	if (p > 0)
		_exit(0);
	setsid();
	signal(SIGHUP, SIG_IGN);
	FILE* f = fopen((d + "/snap_" + std::to_string(ms) + ".pid").c_str(), "w");
	if (f) {
		fprintf(f, "%d\n", (int)getpid());
		fclose(f);
	}
	struct stat st;
	// SNAP_REUSE set: each go file starts one copy from this point, one at a time
	for (int n = 0;; n++) {
		while (stat(go.c_str(), &st) != 0)
			sleep(1);
		if (!getenv("SNAP_REUSE"))
			break;
		unlink(go.c_str());
		pid_t c = fork();
		if (c == 0) {
			go += "_" + std::to_string(n);
			break;
		}
		if (c > 0)
			waitpid(c, nullptr, 0);
	}
	if (!freopen((d + "/run_" + go.substr(go.rfind("go_") + 3) + ".log").c_str(), "w", stdout))
		perror("snap_fork stdout");
	resumed = true;
}

// Two runs from one point: returns 0 in this process, which carries on;
// the copy (returns 1) waits until this process has ended, then carries on
// with stdout in <dir>/split.log.
extern "C" int snap_split(const char* dir)
{
	fflush(nullptr);
	pid_t parent = getpid();
	pid_t p = fork();
	if (p < 0) {
		perror("snap_split");
		return 0;
	}
	if (p > 0)
		return 0;
	setsid();
	signal(SIGHUP, SIG_IGN);
	while (getppid() == parent)
		sleep(5);
	if (!freopen((std::string(dir) + "/split.log").c_str(), "w", stdout))
		perror("snap_split stdout");
	resumed = true;
	return 1;
}
