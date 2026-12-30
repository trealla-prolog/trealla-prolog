#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>

#if defined(__linux__)
#include <sys/syscall.h>
#endif

#if defined(__APPLE__)
#include <Availability.h>
#endif

#if !defined(_WIN32) && !defined(__wasi__) && !defined(__ANDROID__) && !defined(__riscos__)
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#endif

#if !defined(_WIN32) && !defined(__wasi__)
#include <sys/ioctl.h>
#if defined(__sun)
#include <sys/termios.h>
#endif
#endif

#include "history.h"
#include "module.h"
#include "network.h"
#include "parser.h"
#include "query.h"

#ifdef _WIN32
#include <windows.h>
#define unsetenv(p1)
#define setenv(p1,p2,p3) _putenv_s(p1,p2)
#define msleep Sleep
#define localtime_r(p1,p2) (localtime_s((p2),(p1)) ? NULL : (p2))
#else
#include <unistd.h>
static void msleep(int ms)
{
	struct timespec tv = {0};
	tv.tv_sec = (ms) / 1000;
	tv.tv_nsec = ((ms) % 1000) * 1000 * 1000;
	nanosleep(&tv, &tv);
}
#endif

#define MAX_ARGS 128

#ifdef _WIN32

#define MS_PER_SEC      1000ULL     // MS = milliseconds
#define US_PER_MS       1000ULL     // US = microseconds
#define HNS_PER_US      10ULL       // HNS = hundred-nanoseconds (e.g., 1 hns = 100 ns)
#define NS_PER_US       1000ULL

#define HNS_PER_SEC     (MS_PER_SEC * US_PER_MS * HNS_PER_US)
#define NS_PER_HNS      (100ULL)    // NS = nanoseconds
#define NS_PER_SEC      (MS_PER_SEC * US_PER_MS * NS_PER_US)

static int clock_gettime_monotonic(struct timespec *tv)
{
	static LARGE_INTEGER ticksPerSec = {0};
	LARGE_INTEGER ticks;
	double seconds;

	if (!ticksPerSec.QuadPart) {
		QueryPerformanceFrequency(&ticksPerSec);
		if (!ticksPerSec.QuadPart) {
			errno = ENOTSUP;
			return -1;
		}
	}

	QueryPerformanceCounter(&ticks);
	seconds = (double) ticks.QuadPart / (double) ticksPerSec.QuadPart;
	tv->tv_sec = (time_t)seconds;
	tv->tv_nsec = (long)((ULONGLONG)(seconds * NS_PER_SEC) % NS_PER_SEC);
	return 0;
}

// GetSystemTimePreciseAsFileTime() (Windows 8 on) if there is one: GetSystemTimeAsFileTime() moves only at each timer
// tick, about 15.6 ms, so get_time/1 couldn't time anything closer than that.

typedef VOID (WINAPI *filetime_fn)(LPFILETIME);

static int clock_gettime_realtime(struct timespec *tv)
{
	static filetime_fn now_fn;
	filetime_fn fn = __atomic_load_n(&now_fn, __ATOMIC_RELAXED);

	if (!fn) {
		fn = (filetime_fn)(void (*)(void))GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GetSystemTimePreciseAsFileTime");

		if (!fn)
			fn = GetSystemTimeAsFileTime;

		__atomic_store_n(&now_fn, fn, __ATOMIC_RELAXED);
	}

	FILETIME ft;
	ULARGE_INTEGER hnsTime;
	fn(&ft);
	hnsTime.LowPart = ft.dwLowDateTime;
	hnsTime.HighPart = ft.dwHighDateTime;

	// To get POSIX Epoch as baseline, subtract the number of hns intervals from Jan 1, 1601 to Jan 1, 1970.
	hnsTime.QuadPart -= (11644473600ULL * HNS_PER_SEC);

	// modulus by hns intervals per second first, then convert to ns, as not to lose resolution
	tv->tv_nsec = (long) ((hnsTime.QuadPart % HNS_PER_SEC) * NS_PER_HNS);
	tv->tv_sec = (long) (hnsTime.QuadPart / HNS_PER_SEC);
	return 0;
}

#ifdef CLOCK_PROCESS_CPUTIME_ID
static int clock_gettime_process(struct timespec *tv)
{
	FILETIME creation, exit, kernel, user;
	ULARGE_INTEGER kernelTime, userTime;

	if (!GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user)) {
		errno = EINVAL;
		return -1;
	}

	kernelTime.LowPart = kernel.dwLowDateTime;
	kernelTime.HighPart = kernel.dwHighDateTime;
	userTime.LowPart = user.dwLowDateTime;
	userTime.HighPart = user.dwHighDateTime;
	ULONGLONG hnsTime = kernelTime.QuadPart + userTime.QuadPart;
	tv->tv_sec = (time_t)(hnsTime / HNS_PER_SEC);
	tv->tv_nsec = (long)((hnsTime % HNS_PER_SEC) * NS_PER_HNS);
	return 0;
}
#endif

static int my_clock_gettime(clockid_t type, struct timespec *tp)
{
	if (type == CLOCK_MONOTONIC)
		return clock_gettime_monotonic(tp);
	else if (type == CLOCK_REALTIME)
		return clock_gettime_realtime(tp);
#ifdef CLOCK_PROCESS_CPUTIME_ID
	else if (type == CLOCK_PROCESS_CPUTIME_ID)
		return clock_gettime_process(tp);
#endif

	errno = ENOTSUP;
	return -1;
}
#else
#define my_clock_gettime clock_gettime
#endif

uint64_t cpu_time_in_usec(void)
{
	struct timespec now = {0};
#ifdef CLOCK_PROCESS_CPUTIME_ID
	my_clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &now);
#else
	my_clock_gettime(CLOCK_MONOTONIC, &now);
#endif
	return (uint64_t)now.tv_sec * 1000 * 1000 + (now.tv_nsec / 1000);		// 64-bit multiply: a 32-bit time_t overflows
}

uint64_t wall_time_in_usec(void)
{
	struct timespec now = {0};
	my_clock_gettime(CLOCK_REALTIME, &now);
	return (uint64_t)now.tv_sec * 1000 * 1000 + (now.tv_nsec / 1000);
}

uint64_t monotonic_time_in_usec(void)
{
	struct timespec now = {0};
	my_clock_gettime(CLOCK_MONOTONIC, &now);
	return (uint64_t)now.tv_sec * 1000 * 1000 + (now.tv_nsec / 1000);
}

#ifndef __wasi__
static bool bif_shell_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;
	GET_SOURCE_SINK(p1, p1_ctx, filename);
	int status = system(filename);
	TPL_free(filename);

	if (status == 0)
		return true;
	else
		return false;
}

static bool bif_shell_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	char *filename;
	GET_SOURCE_SINK(p1, p1_ctx, filename);
	int status = system(filename);
	TPL_free(filename);
	cell tmp;
	make_int(&tmp, status);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}
#else
static bool bif_shell_1(query *q)
{
	return false;
}

static bool bif_shell_2(query *q)
{
	return false;
}
#endif

static bool bif_getenv_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,any);
	char *filename;
	GET_SOURCE_SINK(p1, p1_ctx, filename);
	const char *value = getenv(filename);
	TPL_free(filename);

	if (!value)
		return false;

	cell tmp;

	if (is_string(p1))
		make_string(&tmp, value);
	else
		make_cstring(&tmp, value);

	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_setenv_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,source_sink);
	char *filename, *filename2;
	GET_SOURCE_SINK(p1, p1_ctx, filename);
	GET_SOURCE_SINK(p2, p2_ctx, filename2);
	setenv(filename, filename2, 1);
	TPL_free(filename2);
	TPL_free(filename);
	return true;
}

static bool bif_unsetenv_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;
	GET_SOURCE_SINK(p1, p1_ctx, filename);
	unsetenv(filename);
	TPL_free(filename);
	return true;
}

bool bif_sleep_1(query *q)
{
	if (q->retry)
		return true;

	GET_FIRST_ARG(p1,number);

	if (is_negative(p1) || (wait_seconds(p1) < 0.0))
		return throw_error(q, p1, p1_ctx, "domain_error", "not_less_than_zero");

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	double secs = wait_seconds(p1);

	if (q->is_task)
		return do_yield(q, (int)(secs * 1000));

	// Sleep to a deadline: counting slices down adds up each one's oversleep,
	// and that grows when threads compete for the cores.

	const uint64_t until = monotonic_time_in_usec() + (uint64_t)(secs * 1000000);
	uint64_t now;

	while (((now = monotonic_time_in_usec()) < until) && !q->halt && !q->pl->halt) {
		CHECK_INTERRUPT();

#if USE_THREADS
		// A thread signal runs now, as in SWI, not when the sleep is over:
		// go on as sleep(Remaining), so the engine delivers it first.

		thread *t = signal_thread(q);

		if (t && block_gives_way(q, true) && list_count(&t->signals)) {
			cell goal[2];
			make_instr(goal, new_atom(q->pl, "sleep"), bif_sleep_1, 1, 1);
			make_float(goal+1, (until - now) / 1000000.0);
			cell *tmp = prepare_call(q, CALL_NOSKIP, goal, q->st.cur_ctx, 1);
			CHECKED(tmp);
			make_call(q, tmp+goal->num_cells);
			q->st.instr = tmp;
			return true;
		}
#endif

		const uint64_t left = until - now;
		errno = 0;
		msleep(left < 10000 ? (int)((left + 999) / 1000) : 10);

		// Woken by a signal: a thread_signal/2's SIGUSR2 can land after the poll above has run what it was sent for,
		// so only a cancel ends the sleep here. A signal, time limit or Ctrl-C is taken going round, as above.

		if ((errno == EINTR) && cancel_pending(q))
			return throw_timeout(q);
	}

	return true;
}

static bool bif_now_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	pl_int secs = wall_time_in_usec() / 1000 / 1000;
	cell tmp;
	make_int(&tmp, secs);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_get_time_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	pl_int us = wall_time_in_usec();
	double secs = us / 1000 / 1000;
	double v = us - (secs * 1000 * 1000);
	double frac = v / 1000 / 1000;
	cell tmp;
	make_float(&tmp, secs + frac);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// Seconds on the monotonic clock, for deadlines a change of the wall clock must not move.

static bool bif_sys_monotonic_time_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	cell tmp;
	make_float(&tmp, (double)monotonic_time_in_usec() / 1000 / 1000);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_wall_time_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	pl_int us = wall_time_in_usec() - q->get_started;
	double secs = us / 1000 / 1000;
	double v = us - (secs * 1000 * 1000);
	double frac = v / 1000 / 1000;
	cell tmp;
	make_float(&tmp, secs + frac);
	return unify (q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_cpu_time_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	double v = ((double)cpu_time_in_usec() - q->st.cpu_time) / 1000 / 1000;
	cell tmp;
	make_float(&tmp, (pl_flt)v);
	return unify (q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// The outputs unified in turn, each looked up afresh: in date_time(Y, Y, ...) binding the first binds the second.

static bool unify_int_outputs(query *q, const pl_int *vals, unsigned n)
{
	for (unsigned i = 0; i < n; i++) {
		cell *p = get_first_arg(q);

		for (unsigned j = 0; j < i; j++)
			p = get_next_arg(q);

		cell tmp;
		make_int(&tmp, vals[i]);

		if (!unify(q, p, q->latest_ctx, &tmp, q->st.cur_ctx))
			return false;
	}

	return true;
}

static bool bif_date_time_7(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);
	GET_NEXT_ARG(p4,var);
	GET_NEXT_ARG(p5,var);
	GET_NEXT_ARG(p6,var);
	GET_NEXT_ARG(p7,var);
	struct timeval cur_time;
	gettimeofday(&cur_time, NULL);
	// tv_sec is a 32-bit long on Windows, so it can't be read through a time_t pointer.
	time_t secs = cur_time.tv_sec;
	struct tm tm = {0};
	localtime_r(&secs, &tm);
	const pl_int vals[] = {tm.tm_year+1900, tm.tm_mon+1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec, cur_time.tv_usec/1000};
	return unify_int_outputs(q, vals, 7);
}

static bool bif_date_time_6(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);
	GET_NEXT_ARG(p4,var);
	GET_NEXT_ARG(p5,var);
	GET_NEXT_ARG(p6,var);
	struct tm tm = {0};
	time_t now = time(NULL);
	localtime_r(&now, &tm);
	const pl_int vals[] = {tm.tm_year+1900, tm.tm_mon+1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec};
	return unify_int_outputs(q, vals, 6);
}


// Hosts with no usable POSIX per-thread timer - see USE_POLLED_ALARMS.
// Polling a monotonic deadline from the normal interrupt checks preserves
// nested timers and avoids a helper thread (WASI builds are deliberately
// threadless).

struct alarm_entry_ {
	alarm_entry *next;
	const query *owner;						// the query that set it, compared only
	uint64_t deadline;
	bool fired;
};

// How long until the earliest alarm this thread is waiting on, so the
// scheduler can sleep exactly that long instead of waking on a timer of
// its own to go and look. False when nothing is pending.

static bool earliest_alarm(const alarm_entry *e, uint64_t *deadline)
{
	bool found = false;

	for (; e; e = e->next) {
		if (!e->fired && (!found || (e->deadline < *deadline))) {
			*deadline = e->deadline;
			found = true;
		}
	}

	return found;
}

bool next_alarm_delay(query *q, unsigned *ms)
{
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;
	uint64_t best;

	if (!self->alarms || !earliest_alarm(self->alarms, &best))
		return false;

	uint64_t now = monotonic_time_in_usec(), left = best <= now ? 0 : (best - now + 999) / 1000;
	*ms = left > INT_MAX ? INT_MAX : (unsigned)left;		// callers take it as an int
	return true;
}

// The ms on the monotonic clock a parked task's earliest timer is due, so it is woken to take it.

bool task_alarm_due(const query *task, uint64_t *ms)
{
	uint64_t best;

	if (!task->alarms || !earliest_alarm(task->alarms, &best))
		return false;

	*ms = (best + 999) / 1000;
	return true;
}

// A task's timers it never cancelled, as it ends.

void free_alarms(alarm_entry *e)
{
	while (e) {
		alarm_entry *next = e->next;
		TPL_free(e);
		e = next;
	}
}

// A query ending without unwinding, out of memory or by '$abort', ran no catch/3 handler to cancel its timers: drop
// them, and a timeout one of them raised, before they fire in the thread's next query.

void drop_alarms(query *q)
{
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;
	alarm_entry **slot = &self->alarms;

	while (*slot) {
		alarm_entry *e = *slot;

		if (e->owner != q) {
			slot = &e->next;
			continue;
		}

		*slot = e->next;

		if (self->timedout_by == e) {
			self->timedout = 0;
			self->timedout_by = NULL;
		}

		TPL_free(e);
	}
}

// An engine's timers are on the thread running it only while it runs, ahead of the asker's, which go on applying, so
// one it set fires in it rather than in its caller, as in SWI. A timeout one raised waits with it in between.

void enter_alarms(query *e)
{
	thread *self = e->thread_ptr ? e->thread_ptr : e->pl->main_thread;

	if (e->alarms) {
		alarm_entry *tail = e->alarms;

		while (tail->next)
			tail = tail->next;

		tail->next = self->alarms;
		self->alarms = e->alarms;
		e->alarms = NULL;
	}

	if (!e->timedout_by)
		return;

	if (!self->timedout) {
		self->timedout = e->timedout;
		self->timedout_by = e->timedout_by;
	} else
		e->timedout_by->fired = false;		// the asker's goes first: this one fires again at the next look

	e->timedout = 0;
	e->timedout_by = NULL;
}

void leave_alarms(query *e)
{
	thread *self = e->thread_ptr ? e->thread_ptr : e->pl->main_thread;
	alarm_entry **slot = &self->alarms, **tail = &e->alarms;

	while (*tail)
		tail = &(*tail)->next;

	while (*slot) {
		alarm_entry *a = *slot;

		if (a->owner != e) {
			slot = &a->next;
			continue;
		}

		*slot = a->next;
		a->next = NULL;
		*tail = a;
		tail = &a->next;
	}

	if (self->timedout_by && (self->timedout_by->owner == e)) {
		e->timedout = self->timedout;
		e->timedout_by = self->timedout_by;
		self->timedout = 0;
		self->timedout_by = NULL;
	}
}

bool has_expired_alarm(query *q)
{
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;
	uint64_t now = monotonic_time_in_usec();

	for (alarm_entry *e = self->alarms; e; e = e->next) {
		if (!e->fired && now >= e->deadline) {
			e->fired = true;
			self->timedout_by = e;
			return true;
		}
	}

	return false;
}

static bool bif_sys_alarm_2(query *q)
{
	GET_FIRST_ARG(p1,number);
	GET_NEXT_ARG(p2,integer_or_var);
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;

	// Ms, or seconds for a float, capped at 1e15 ms: in an int, 2200000 s was negative and 4294967.3 s some 4 ms

	pl_flt ms;
	num_to_double(p1, &ms);

	if (is_float(p1))
		ms *= 1000;

	if (isnan(ms) || (ms < 0.0) || is_negative(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "positive_integer");

	uint64_t time_ms = ms > 1e15 ? (uint64_t)1e15 : (uint64_t)ms;

	if (time_ms == 0) {
		if (!is_integer(p2))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "timer");

		alarm_entry *e = get_voidptr(p2);
		alarm_entry **slot = &self->alarms;

		while (*slot && (*slot != e))
			slot = &(*slot)->next;

		if (!*slot)
			return throw_error(q, p2, p2_ctx, "domain_error", "timer");

		*slot = e->next;

		// A timeout sig_atomic/1 held goes with the alarm that raised it, as in SWI.

		if (self->timedout_by == e) {
			self->timedout = 0;
			self->timedout_by = NULL;
		}

		TPL_free(e);
		return true;
	}

	alarm_entry *e = TPL_calloc(1, sizeof(alarm_entry));
	CHECKED(e);
	e->deadline = monotonic_time_in_usec() + (time_ms * 1000);
	e->owner = q;
	e->next = self->alarms;
	self->alarms = e;

	cell tmp;
	make_ptr(&tmp, e);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_busy_1(query *q)
{
	GET_FIRST_ARG(p1,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	pl_int elapse = get_smallint(p1);

	if (elapse < 0)
		return true;

	// Limit to 60 seconds...

	if (elapse > (60 * 1000))
		return true;

	pl_uint started = wall_time_in_usec() / 1000;
	pl_uint end = started + elapse;

	while (((wall_time_in_usec() / 1000)  < end) && !q->halt && !q->pl->halt) {
		CHECK_INTERRUPT();
	}

	return true;
}

// The baseline is q->cpu_time, not q->st.cpu_time: the latter is part of
// the machine state, so it is restored on backtracking and a REDO would be
// timed from the original call rather than from the redo (issue #1050).
// It is also the query start time that statistics/2 and cpu_time/1 report
// against, which time/1 has no business resetting.

static bool bif_sys_timer_0(query *q)
{
	q->cpu_time = cpu_time_in_usec();
	q->total_inferences = 0;
	return true;
}

static bool bif_sys_elapsed_0(query *q)
{
	q->total_inferences--;
	uint64_t cpu_now = cpu_time_in_usec();
	uint64_t cpu_elapsed = cpu_now - q->cpu_time;
	double lips = (1.0 / ((double)cpu_elapsed/1000/1000)) * q->total_inferences;
	cell tmp;
	make_int(&tmp, q->total_inferences);
	char tmpbuf[80];
	format_integer(tmpbuf, &tmp, 3, '_', 0, 10);
	fprintf(stderr, "%% CPU elapsed %.3fs, %s inferences, %.3f MLips\n", (double)cpu_elapsed/1000/1000, tmpbuf, lips/1000/1000);
	if (q->is_redo) fprintf(stdout, "  ");
	q->total_inferences = 0;
	q->cpu_time = cpu_now;
	return true;
}

static bool bif_time_1(query *q)
{
	if (q->retry) {
		bif_sys_elapsed_0(q);
		return false;
	}

	GET_FIRST_ARG(p1,callable);
	bool status;

	if (!goal_arg_ok(q, p1, p1_ctx, &status))
		return status;

	bif_sys_timer_0(q);
	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 4);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_sys_elapsed_s, bif_sys_elapsed_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	CHECKED(push_barrier(q));
	q->st.instr = tmp;
	return true;
}

static bool bif_get_unbuffered_code_1(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_integer(p1) && (get_smallint(p1) < -1))
		return throw_error(q, p1, p1_ctx, "representation_error", "in_character_code");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	int ch = str->is_string ? tpl_getc(str) : history_getch_fd(fileno(str->fp));

	if (ch == 4)
		ch = -1;

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield(q, 1);
	}

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	if ((ch == '\n') || (ch == EOF))
		str->did_getc = false;

	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

#if !defined(_WIN32) && !defined(__wasi__)
// The live window size, which is not the same thing as the terminfo
// 'li'/'co' numbers: those are the type's nominal size (24x80 for an
// xterm) and do not move when the window is resized.
//
// Tries each of the standard streams because any one of them may be a
// pipe while another is still the terminal - `tpl < script.pl` being the
// obvious case. Fails silently when none of them is a terminal, so a
// caller can fall back rather than having to catch.

static bool bif_sys_tty_size_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	static const int fds[] = {STDOUT_FILENO, STDERR_FILENO, STDIN_FILENO};
	struct winsize ws = {0};
	bool got = false;

	for (unsigned i = 0; !got && (i < sizeof(fds)/sizeof(fds[0])); i++) {
		if (!ioctl(fds[i], TIOCGWINSZ, &ws) && ws.ws_row && ws.ws_col)
			got = true;
	}

	if (!got)
		return false;

	cell tmp;
	make_int(&tmp, ws.ws_row);

	if (!unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx))
		return false;

	make_int(&tmp, ws.ws_col);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}
#endif

static bool bif_get_unbuffered_char_1(query *q)
{
	GET_FIRST_ARG(p1,in_character_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_integer(p1) && (get_smallint(p1) < -1))
		return throw_error(q, p1, p1_ctx, "representation_error", "in_character_code");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	int ch = str->is_string ? tpl_getc(str) : history_getch_fd(fileno(str->fp));

	if (ch == 4)
		ch = -1;

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield(q, 1);
	}

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	if ((ch == '\n') || (ch == EOF))
		str->did_getc = false;

	if (ch == -1) {
		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	n = put_char_utf8(tmpbuf, ch);
	cell tmp;
	make_smalln(&tmp, tmpbuf, n);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

#if !defined(_WIN32) && !defined(__wasi__)
// Closes a popen() FILE by pclose(), so the command sees the end of its input and is waited for; its status isn't ours.
// With SIGCHLD ignored, as fork/1 leaves it, children reap themselves and macOS's pclose() waits for all of them.

void tpl_pclose(FILE *fp)
{
	struct sigaction sa;

	if (!sigaction(SIGCHLD, NULL, &sa) && (sa.sa_handler == SIG_IGN))
		fclose(fp);
	else
		pclose(fp);
}

static bool bif_popen_4(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,atom);
	GET_NEXT_ARG(p3,var);
	GET_NEXT_ARG(p4,list_or_nil);

	// Options are validated BEFORE new_stream() and before the filename
	// is allocated, so no error exit below has a slot or a buffer to
	// unwind. Previously both were taken first and every exit had to
	// release them by hand - see bif_threads.c for the same change.
	//
	// std_alias records alias(current_input/output/error), which needs
	// the slot number and so can only be applied after the commit.

	// Shape-check the command first, so that a bad command still wins
	// over a bad option exactly as it did before. This allocates
	// nothing - the string is only materialised after the loop.

	if (!is_atom(p1) && !is_iso_list(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "source_sink");

	if (is_iso_list(p1) && !scan_is_chars_list(q, p1, p1_ctx, true))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	cell *alias = NULL;
	int std_alias = 0;			// 0 none, 1 input, 2 output, 3 error
	bool binary = false;
	int eof_action = eof_action_eof_code;
	PROLOG_LIST_HANDLER(p4);

	while (is_list(p4)) {
		cell *h = PROLOG_LIST_HEAD(p4);
		cell *c = deref(q, h, p4_ctx);

		if (is_var(c))
			return throw_error(q, c, q->latest_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		if (is_compound(c) && (get_arity(c) == 1)) {
			cell *name = c + 1;
			name = deref(q, name, q->latest_ctx);

			if (get_named_stream(q->pl, name) >= 0)
				return throw_error(q, c, q->latest_ctx, "permission_error", "open,source_sink");

			if (!CMP_STRING_TO_CSTR(q, c, "alias")) {
				if (!CMP_STRING_TO_CSTR(q, name, "current_input"))
					std_alias = 1;
				else if (!CMP_STRING_TO_CSTR(q, name, "current_output"))
					std_alias = 2;
				else if (!CMP_STRING_TO_CSTR(q, name, "current_error"))
					std_alias = 3;
				else
					alias = name;
			} else if (!CMP_STRING_TO_CSTR(q, c, "type")) {
				if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "binary"))
					binary = true;
				else if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "text"))
					binary = false;
			} else if (!CMP_STRING_TO_CSTR(q, c, "eof_action")) {
				if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "error"))
					eof_action = eof_action_error;
				else if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "eof_code"))
					eof_action = eof_action_eof_code;
				else if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "reset"))
					eof_action = eof_action_reset;
			}
		} else
			return throw_error(q, c, q->latest_ctx, "domain_error", "stream_option");

		p4 = PROLOG_LIST_TAIL(p4);
		p4 = deref(q, p4, p4_ctx);
		p4_ctx = q->latest_ctx;

		if (is_var(p4))
			return throw_error(q, p4, p4_ctx, "instantiation_error", "args_not_sufficiently_instantiated");
	}

	// Now materialise the command name. Already shape-checked above,
	// so this cannot fail and nothing below has to release it early.

	char *src = is_atom(p1) ? DUP_STRING(q, p1)
	                        : chars_list_to_string(q, p1, p1_ctx);
	char *filename = src;

	// Commit. From here only popen() itself can fail, and that path
	// still has to release the slot.

	int n = new_stream(q->pl);

	if (n < 0) {
		TPL_free(src);
		return throw_error(q, p1, p1_ctx, "resource_error", "too_many_streams");
	}

	stream *str = &q->pl->streams[n];
	str->is_pipe = true;
	str->is_popen = true;
	CHECKED(str->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL));
	CHECKED(str->filename = TPL_strdup(filename));
	CHECKED(str->mode = DUP_STRING(q, p2));
	str->binary = binary;
	str->eof_action = eof_action;

	if (!strcmp(str->mode, "read"))
		str->fp = popen(filename, "r");				// not "rb", which popen() refuses, and is the same
	else if (!strcmp(str->mode, "write"))
		str->fp = popen(filename, "w");
	else {
		TPL_free(src);
		unwind_stream(q, n);
		return throw_error(q, p2, p2_ctx, "domain_error", "io_mode");
	}

	TPL_free(src);

	if (!str->fp) {
		bool is_read = !strcmp(str->mode, "read");
		unwind_stream(q, n);

		if ((errno == EACCES) || (!is_read && (errno == EROFS)))
			return throw_error(q, p1, p1_ctx, "permission_error", "open,source_sink");
		else
			return throw_error(q, p1, p1_ctx, "existence_error", "source_sink");
	}

	// Named only once it is there, as a failed popen() frees the slot.

	if (std_alias == 1)
		q->pl->current_input = n;
	else if (std_alias == 2)
		q->pl->current_output = n;
	else if (std_alias == 3)
		q->pl->current_error = n;
	else if (alias)
		sl_app(str->alias, DUP_STRING(q, alias), NULL);

	str->fp_out = str->fp;
	stream_ready(str);
	cell tmp;
	make_int(&tmp, n);
	tmp.flags |= FLAG_INT_STREAM;
	unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	return true;
}

static bool bif_pclose_1(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!str->is_pipe || !str->is_popen)
		return throw_error(q, pstr, pstr_ctx, "domain_error", "popen");

	// As close/1: the pclose() comes as the stream is freed, by the last thread using it (tpl_close()).
	return stream_close(q, n);
}
#endif

#if defined(_WIN32) || (!defined(__wasi__) && !defined(__ANDROID__) && !defined(__riscos__))
#define TPL_PROCESS_CREATE 1
#endif

#if TPL_PROCESS_CREATE

#ifdef _WIN32
#define PATH_LIST_SEP ';'
#define PATH_DIR_SEP '\\'

static bool is_runnable_file(const char *name)
{
	DWORD a = GetFileAttributesA(name);
	return (a != INVALID_FILE_ATTRIBUTES) && !(a & FILE_ATTRIBUTE_DIRECTORY);
}
#else
#define PATH_LIST_SEP ':'
#define PATH_DIR_SEP '/'

static bool is_runnable_file(const char *name)
{
	struct stat st;
	return !stat(name, &st) && S_ISREG(st.st_mode) && !access(name, X_OK);
}
#endif

// process_create/3's path(Exe), as SWI does: the first Dir/Exe that can be run, Dir from the parent's PATH (empty is
// the current directory), on Windows also Exe with each PATHEXT extension. The name is to TPL_free, NULL if none.

static char *find_in_path(const char *exe)
{
	const char *path = getenv("PATH");

	if (!path || !*exe)
		return NULL;

#ifdef _WIN32
	const char *exts = getenv("PATHEXT");

	if (!exts || !*exts)
		exts = ".COM;.EXE;.BAT;.CMD";

	const char *base = exe + strcspn(exe, "/\\");
	bool has_ext = strchr(base, '.') != NULL;
#else
	const char *exts = "";
	bool has_ext = true;
#endif

	size_t exe_len = strlen(exe), exts_len = strlen(exts);

	for (const char *p = path;; ) {
		const char *end = strchr(p, PATH_LIST_SEP);
		size_t dir_len = end ? (size_t)(end - p) : strlen(p);
		const char *dir = dir_len ? p : ".";

		if (!dir_len)
			dir_len = 1;

		char *name = TPL_malloc(dir_len + 1 + exe_len + exts_len + 1);

		if (!name)
			return NULL;

		memcpy(name, dir, dir_len);
		size_t len = dir_len;

		if ((name[len-1] != '/') && (name[len-1] != PATH_DIR_SEP))
			name[len++] = PATH_DIR_SEP;

		memcpy(name+len, exe, exe_len);
		len += exe_len;
		name[len] = '\0';

		if (has_ext && is_runnable_file(name))
			return name;

		for (const char *e = exts; *e; ) {
			size_t e_len = strcspn(e, ";");
			memcpy(name+len, e, e_len);
			name[len+e_len] = '\0';

			if (e_len && is_runnable_file(name))
				return name;

			e += e_len;

			if (*e)
				e++;
		}

		TPL_free(name);

		if (!end)
			return NULL;

		p = end + 1;
	}
}

// The executable: an atom is used as it is (*resolved left NULL), path(Exe) found by find_in_path(); false if thrown

static bool resolve_process_exe(query *q, cell *p1, pl_ctx p1_ctx, char **resolved)
{
	*resolved = NULL;

	if (is_atom(p1))
		return true;

	if ((get_arity(p1) != 1) || CMP_STRING_TO_CSTR(q, p1, "path")) {
		throw_error(q, p1, p1_ctx, "type_error", "atom");
		return false;
	}

	cell *c = deref(q, FIRST_ARG(p1), p1_ctx);
	pl_ctx c_ctx = q->latest_ctx;

	if (is_var(c)) {
		throw_error(q, c, c_ctx, "instantiation_error", "not_sufficiently_instantiated");
		return false;
	}

	if (!is_atom(c)) {
		throw_error(q, c, c_ctx, "type_error", "atom");
		return false;
	}

	if (!end_text(q, &c)) {
		throw_error(q, p1, p1_ctx, "resource_error", "memory");
		return false;
	}

	if (!(*resolved = find_in_path(C_STR(q, c)))) {
		throw_error(q, p1, p1_ctx, "existence_error", "source_sink");
		return false;
	}

	return true;
}

// pipe(Stream, StreamOptions): only type(+Type) and encoding(+Encoding) are
// recognised, the same subset SWI-Prolog documents for SICStus compatibility
// (issue #1153). encoding(_) takes the names open/4's own option does, and
// changes nothing.

// throw_error() can return true (a matching catch/3 was found) even though
// it just threw, so `return throw_error(...)` from a plain helper leaks
// that true up as if nothing had happened - the caller's `if (!helper())`
// then never fires and execution carries on with a half-built pipe. Call
// it as a statement and always return a fixed false instead, the same way
// parse_read_params() (bif_streams.c) already does.

static bool process_create_pipe_opts(query *q, cell *opts, pl_ctx opts_ctx, bool *binary)
{
	PROLOG_LIST_HANDLER(opts);
	cell *octet = NULL;
	pl_ctx octet_ctx = 0;

	while (is_iso_list(opts)) {
		cell *h = PROLOG_LIST_HEAD(opts);
		cell *c = deref(q, h, opts_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_var(c)) {
			throw_error(q, c, c_ctx, "instantiation_error", "stream_option");
			return false;
		}

		if (!is_compound(c) || (get_arity(c) != 1)) {
			throw_error(q, c, c_ctx, "domain_error", "stream_option");
			return false;
		}

		cell *name = deref(q, c+1, c_ctx);
		pl_ctx name_ctx = q->latest_ctx;

		if (is_var(name)) {
			throw_error(q, name, name_ctx, "instantiation_error", "stream_option");
			return false;
		}

		if (!is_atom(name)) {
			throw_error(q, c, c_ctx, "domain_error", "stream_option");
			return false;
		}

		if (!CMP_STRING_TO_CSTR(q, c, "type")) {
			if (!CMP_STRING_TO_CSTR(q, name, "binary"))
				*binary = true;
			else if (!CMP_STRING_TO_CSTR(q, name, "text"))
				*binary = false;
			else {
				throw_error(q, c, c_ctx, "domain_error", "stream_option");
				return false;
			}
		} else if (!CMP_STRING_TO_CSTR(q, c, "encoding")) {
			if (!CMP_STRING_TO_CSTR(q, name, "octet")) {
				octet = c;
				octet_ctx = c_ctx;
			} else if (!is_text_encoding(q, name)) {
				throw_error(q, c, c_ctx, "domain_error", "stream_option");
				return false;
			}
		} else {
			throw_error(q, c, c_ctx, "domain_error", "stream_option");
			return false;
		}

		opts = PROLOG_LIST_TAIL(opts);
		opts = deref(q, opts, opts_ctx);
		opts_ctx = q->latest_ctx;
	}

	if (is_var(opts)) {
		throw_error(q, opts, opts_ctx, "instantiation_error", "stream_option");
		return false;
	}

	if (!is_nil(opts)) {
		throw_error(q, opts, opts_ctx, "type_error", "list");
		return false;
	}

	if (octet && !*binary) {
		throw_error(q, octet, octet_ctx, "domain_error", "stream_option");
		return false;
	}

	return true;
}

// The child's environment for env/1 and environment/1, kept NULL-terminated for posix_spawn().

typedef struct {
	char **v;
	size_t n, cap;
} proc_env;

static size_t proc_env_keylen(const char *e)
{
	const char *eq = strchr(e + (*e == '='), '=');		// Windows' "=C:=C:\dir" is keyed "=C:"
	return eq ? (size_t)(eq - e) : strlen(e);
}

// Adds K=V, replacing any K already there: names are caseless on Windows.

static bool proc_env_put(proc_env *env, char *entry)
{
	if (!entry)
		return false;

	size_t kl = proc_env_keylen(entry);

	for (size_t i = 0; i < env->n; ) {
#ifdef _WIN32
		bool same = (proc_env_keylen(env->v[i]) == kl) && !_strnicmp(env->v[i], entry, kl);
#else
		bool same = (proc_env_keylen(env->v[i]) == kl) && !strncmp(env->v[i], entry, kl);
#endif

		if (same) {
			TPL_free(env->v[i]);
			env->v[i] = env->v[--env->n];
		} else
			i++;
	}

	if (env->n + 1 >= env->cap) {
		size_t cap = env->cap ? env->cap * 2 : 64;
		char **v = TPL_realloc(env->v, sizeof(char*) * cap);

		if (!v) {
			TPL_free(entry);
			return false;
		}

		env->v = v;
		env->cap = cap;
	}

	env->v[env->n++] = entry;
	env->v[env->n] = NULL;
	return true;
}

static void proc_env_clear(proc_env *env)
{
	for (size_t i = 0; i < env->n; i++)
		TPL_free(env->v[i]);

	env->n = 0;

	if (env->v)
		env->v[0] = NULL;
}

#if defined(__APPLE__)
#include <crt_externs.h>
#define TPL_ENVIRON (*_NSGetEnviron())
#elif !defined(_WIN32)
extern char **environ;
#define TPL_ENVIRON environ
#endif

// This process's environment as it is now, so setenv/2 is seen.

static bool proc_env_inherit(proc_env *env)
{
	bool ok = true;
#ifdef _WIN32
	char *block = GetEnvironmentStringsA();

	if (!block)
		return false;

	for (const char *e = block; ok && *e; e += strlen(e) + 1)
		ok = proc_env_put(env, TPL_strdup(e));

	FreeEnvironmentStringsA(block);
#else
	for (char **e = TPL_ENVIRON; ok && e && *e; e++) {
		if (strchr(*e, '='))
			ok = proc_env_put(env, TPL_strdup(*e));
	}
#endif
	return ok;
}

// One K=V of env/1 or environment/1 as "K=V", or NULL if it is not that shape, which is passed over.

static char *proc_env_entry(query *q, cell *c, pl_ctx c_ctx)
{
	if (!is_compound(c) || (get_arity(c) != 2) || !is_named(c, g_eq_s))
		return NULL;

	cell *k = deref(q, c + 1, c_ctx);
	cell *v = deref(q, c + 1 + c[1].num_cells, c_ctx);
	SB(pr);

	if (!end_text(q, &k) || !end_text(q, &v))
		return NULL;

	if (is_atom(k) && is_atom(v)) {
		SB_sprintf(pr, "%s=%s", C_STR(q, k), C_STR(q, v));
	} else if (is_atom(k) && is_smallint(v)) {
		SB_sprintf(pr, "%s=%lld", C_STR(q, k), (long long)get_smallint(v));
	} else {
		SB_free(pr);
		return NULL;
	}

	char *s = TPL_strdup(SB_cstr(pr));
	SB_free(pr);
	return s;
}

// env/1 starts from nothing, environment/1 from what this process has; either may come more than once.

static bool proc_env_option(query *q, proc_env *env, bool *use_env, bool fresh, cell *l, pl_ctx l_ctx)
{
	if (fresh)
		proc_env_clear(env);
	else if (!*use_env && !proc_env_inherit(env))
		return false;

	*use_env = true;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		cell *kv = deref(q, h, l_ctx);
		char *entry = proc_env_entry(q, kv, q->latest_ctx);

		if (entry && !proc_env_put(env, entry))
			return false;

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return true;
}

#endif

#if TPL_PROCESS_CREATE && !defined(_WIN32)

// Wires up one end of a stdin/stdout/stderr pipe(Stream[, StreamOptions])
// onto child_target_fd (0, 1 or 2) and wraps this process's end in a new
// stream. to_child true means this process writes and the child reads
// (stdin); false means the reverse (stdout/stderr).
//
// Closes both raw fds in the child as well as dup2'ing the one it needs:
// posix_spawn() otherwise inherits every non-CLOEXEC fd, so without this
// the child would also get its own copy of the end that is supposed to
// stay only on this side - a stdin child never seeing EOF even after this
// process closed its own copy, because it was still holding the write end
// open itself (#1153).
//
// *keep_open_fd receives the fd this process must still close once
// posix_spawnp() returns (its raw copy of the end handed to the child);
// *out_n receives the new stream number for the end this process keeps.

static bool process_create_pipe(query *q, posix_spawn_file_actions_t *file_actions,
	int child_target_fd, bool to_child, bool binary, int *keep_open_fd, int *out_n)
{
	int fds[2];

	if (pipe(fds))
		return false;

	int child_fd = to_child ? fds[0] : fds[1];
	int this_fd = to_child ? fds[1] : fds[0];
	posix_spawn_file_actions_adddup2(file_actions, child_fd, child_target_fd);
	posix_spawn_file_actions_addclose(file_actions, fds[0]);
	posix_spawn_file_actions_addclose(file_actions, fds[1]);
	*keep_open_fd = child_fd;

	int n = new_stream(q->pl);

	if (n < 0) {
		close(fds[0]);
		close(fds[1]);
		throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "too_many_streams");
		return false;
	}

	q->pl->streams[n].fp = fdopen(this_fd, to_child ? (binary?"wb":"w") : (binary?"rb":"r"));
	q->pl->streams[n].fp_out = q->pl->streams[n].fp;
	q->pl->streams[n].is_pipe = true;
	q->pl->streams[n].binary = binary;
	CHECKED(q->pl->streams[n].mode = TPL_strdup(to_child ? "write" : "read"));
	stream_ready(&q->pl->streams[n]);
	*out_n = n;
	return true;
}

// The FILE behind a stdin/stdout/stderr(stream(S)) option, or NULL with *ret what the error thrown gave

static FILE *process_option_file(query *q, cell *c, pl_ctx c_ctx, cell *name, pl_ctx name_ctx, bool input, bool *ret)
{
	if (get_arity(name) != 1) {
		*ret = throw_error(q, c, c_ctx, "domain_error", "process_create_option");
		return NULL;
	}

	cell *ns = deref(q, name+1, name_ctx);
	pl_ctx ns_ctx = q->latest_ctx;

	if (is_var(ns)) {
		*ret = throw_error(q, ns, ns_ctx, "instantiation_error", "args_not_sufficiently_instantiated");
		return NULL;
	}

	int n = get_stream(q, ns);

	if (n < 0) {
		*ret = throw_error(q, ns, ns_ctx, "existence_error", "stream");
		return NULL;
	}

	stream *str = &q->pl->streams[n];
	bool reads = str->mode && (!strcmp(str->mode, "read") || !strcmp(str->mode, "update"));
	bool writes = str->mode && strcmp(str->mode, "read");
	FILE *fp = str->is_string || (input ? !reads : !writes) ? NULL : input ? str->fp_in : str->fp_out;

	if (!fp) {
		*ret = throw_error(q, ns, ns_ctx, "permission_error", input ? "input,stream" : "output,stream");
		return NULL;
	}

	if (!input)
		tpl_flush(str);

	return fp;
}

#define RETURN_CLEANUP(x) do { ret = (x); goto done; } while (0)

static bool bif_process_create_3(query *q)
{
	GET_FIRST_ARG(p1,atom_or_compound);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p3,list_or_nil);
	char *src = NULL;
	char *filename;

	if (!resolve_process_exe(q, p1, p1_ctx, &src))
		return false;

	// Everything taken from here on is given back at done, on the way out of every path.

	int args = 0;
	char *arguments[MAX_ARGS] = {NULL};
	proc_env env = {0};
	bool use_env = false;
	posix_spawn_file_actions_t file_actions;
	posix_spawnattr_t attrp;
	bool spawn_init = false, spawned = false, ret = true;
	int child_stdin_fd = -1, child_stdout_fd = -1, child_stderr_fd = -1;
	cell *ppid = NULL;
	pl_ctx ppid_ctx = 0;
	pid_t pid;
	int ok = 0;
	bool found = src != NULL;	// path(Exe), so spawned by its full name with no search of PATH

	if (found)
		filename = src;
	else if (is_atom(p1))
		filename = src = DUP_STRING(q, p1);
	else
		RETURN_CLEANUP(throw_error(q, p1, p1_ctx, "domain_error", "source_sink"));

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			RETURN_CLEANUP(throw_error(q, p1, p1_ctx, "type_error", "atom"));

		src = chars_list_to_string(q, p1, p1_ctx);
		filename = src;
	}

	arguments[args++] = TPL_strdup(filename);
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		if (args >= (MAX_ARGS - 1))
			RETURN_CLEANUP(throw_error(q, p2, p2_ctx, "resource_error", "args"));

		cell *h = PROLOG_LIST_HEAD(p2);
		cell *c = deref(q, h, p2_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (!is_atom(c))
			RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "args"));

		arguments[args++] = DUP_STRING(q, c);
		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	arguments[args] = NULL;
	posix_spawn_file_actions_init(&file_actions);
	posix_spawnattr_init(&attrp);
	spawn_init = true;
	PROLOG_LIST_HANDLER(p3);

	while (is_iso_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		cell *c = deref(q, h, p3_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1)) {
			cell *name = c + 1;
			name = deref(q, name, c_ctx);
			pl_ctx name_ctx = q->latest_ctx;

			if (!CMP_STRING_TO_CSTR(q, c, "process") || !CMP_STRING_TO_CSTR(q, c, "pid")) {
				ppid = name;
				ppid_ctx = name_ctx;
			} else if (!CMP_STRING_TO_CSTR(q, c, "detached")) {
				// Only detached(true) starts a new session; detached(false) is the default.

				if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "true")) {
#if (defined(__GLIBC__) && (__GLIBC__ < 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ < 26))) || !defined(POSIX_SPAWN_SETSID)
					RETURN_CLEANUP(throw_error(q, c, c_ctx, "system_error", "posix_spawnattr_setflags"));
#else
					posix_spawnattr_setflags(&attrp, POSIX_SPAWN_SETSID);
#endif
				}
			} else if (!CMP_STRING_TO_CSTR(q, c, "cwd")) {
				// 2.29, not the 2.26 the 'detached' case above wants:
				// POSIX_SPAWN_SETSID arrived in glibc 2.26 but
				// posix_spawn_file_actions_addchdir_np only in 2.29. Sharing
				// the 2.26 test let 2.26-2.28 fall through to a call that is
				// not declared and does not link - Raspberry Pi OS Buster
				// (glibc 2.28) is one such.
				//
				// The unsupported cases exclude the CALL, not merely
				// return before reaching it. An #if around the return
				// leaves the call compiled, and while the compiler drops it
				// as unreachable - at -O0 as well as -O3, so the link is
				// fine either way - it parses it first, and warns on every
				// build.
				//
				// Apple has both spellings, split at macOS 26: the
				// unsuffixed one is __API_AVAILABLE(macos(26.0)) and _np is
				// deprecated from the same release. Selecting on __x86_64__
				// looked right only because Apple Silicon and macOS 26
				// arrived together; the axis is the OS, not the
				// architecture.
				//
				// The test is the DEPLOYMENT TARGET, not the SDK
				// (__MAC_OS_X_VERSION_MAX_ALLOWED): a newer SDK declares the
				// unsuffixed call for an older target too, but it weak-links
				// and is null at runtime on the OS actually being targeted.
#if (defined(__GLIBC__) && (__GLIBC__ < 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ < 29))) \
	|| defined(__OpenBSD__)
				RETURN_CLEANUP(throw_error(q, c, c_ctx, "system_error", "posix_spawn_file_actions_addchdir"));
#else
				if (!end_text(q, &name))
					RETURN_CLEANUP(throw_error(q, c, c_ctx, "resource_error", "memory"));

				const char *cwd = C_STR(q, name);
#if !defined(_WIN32) && !defined(__wasi__) && !defined(__ANDROID__) && !defined(__NetBSD__) \
	&& !(defined(__APPLE__) && defined(__MAC_OS_X_VERSION_MIN_REQUIRED) \
		&& __MAC_OS_X_VERSION_MIN_REQUIRED >= 260000)
				posix_spawn_file_actions_addchdir_np(&file_actions, cwd);
#else
				posix_spawn_file_actions_addchdir(&file_actions, cwd);
#endif
#endif
			} else if ((!CMP_STRING_TO_CSTR(q, c, "env") || !CMP_STRING_TO_CSTR(q, c, "environment")) && is_list_or_nil(name)) {
				if (!proc_env_option(q, &env, &use_env, !CMP_STRING_TO_CSTR(q, c, "env"), name, name_ctx))
					RETURN_CLEANUP(throw_error(q, c, c_ctx, "resource_error", "memory"));
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdin") && !CMP_STRING_TO_CSTR(q, name, "std")) {
				;	// inherited, as on Windows and in SWI: dup2 of the current stream's index took it as an fd
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdin") && !CMP_STRING_TO_CSTR(q, name, "null")) {
				posix_spawn_file_actions_addopen(&file_actions, 0, "/dev/null", O_RDONLY, 0);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdin") && !CMP_STRING_TO_CSTR(q, name, "pipe")
				&& is_compound(name) && (get_arity(name) == 1) && is_var(name+1)) {
				cell *ns = deref(q, name+1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				int n;
				if (!process_create_pipe(q, &file_actions, 0, true, false, &child_stdin_fd, &n))
					RETURN_CLEANUP(false);
				cell tmp;
				make_int(&tmp, n);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdin") && !CMP_STRING_TO_CSTR(q, name, "pipe")
				&& is_compound(name) && (get_arity(name) == 2) && is_var(name+1)) {
				cell *ns = deref(q, name+1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				cell *opts = deref(q, name+2, name_ctx);
				pl_ctx opts_ctx = q->latest_ctx;
				bool binary = false;
				if (!process_create_pipe_opts(q, opts, opts_ctx, &binary))
					RETURN_CLEANUP(false);
				int n;
				if (!process_create_pipe(q, &file_actions, 0, true, binary, &child_stdin_fd, &n))
					RETURN_CLEANUP(false);
				cell tmp;
				make_int(&tmp, n);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdin") && !CMP_STRING_TO_CSTR(q, name, "stream")) {
				FILE *fp = process_option_file(q, c, c_ctx, name, name_ctx, true, &ret);
				if (!fp) goto done;
				posix_spawn_file_actions_adddup2(&file_actions, fileno(fp), 0);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdout") && !CMP_STRING_TO_CSTR(q, name, "std")) {
				;	// inherited, as stdin(std)
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdout") && !CMP_STRING_TO_CSTR(q, name, "null")) {
				posix_spawn_file_actions_addopen(&file_actions, 1, "/dev/null", O_WRONLY, 0);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdout") && !CMP_STRING_TO_CSTR(q, name, "pipe")
				&& is_compound(name) && (get_arity(name) == 1) && is_var(name+1)) {
				cell *ns = deref(q, name+1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				int n;
				if (!process_create_pipe(q, &file_actions, 1, false, false, &child_stdout_fd, &n))
					RETURN_CLEANUP(false);
				cell tmp;
				make_int(&tmp, n);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdout") && !CMP_STRING_TO_CSTR(q, name, "pipe")
				&& is_compound(name) && (get_arity(name) == 2) && is_var(name+1)) {
				cell *ns = deref(q, name+1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				cell *opts = deref(q, name+2, name_ctx);
				pl_ctx opts_ctx = q->latest_ctx;
				bool binary = false;
				if (!process_create_pipe_opts(q, opts, opts_ctx, &binary))
					RETURN_CLEANUP(false);
				int n;
				if (!process_create_pipe(q, &file_actions, 1, false, binary, &child_stdout_fd, &n))
					RETURN_CLEANUP(false);
				cell tmp;
				make_int(&tmp, n);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stdout") && !CMP_STRING_TO_CSTR(q, name, "stream")) {
				FILE *fp = process_option_file(q, c, c_ctx, name, name_ctx, false, &ret);
				if (!fp) goto done;
				posix_spawn_file_actions_adddup2(&file_actions, fileno(fp), 1);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stderr") && !CMP_STRING_TO_CSTR(q, name, "std")) {
				;	// inherited, as stdin(std)
			} else if (!CMP_STRING_TO_CSTR(q, c, "stderr") && !CMP_STRING_TO_CSTR(q, name, "null")) {
				posix_spawn_file_actions_addopen(&file_actions, 2, "/dev/null", O_WRONLY, 0);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stderr") && !CMP_STRING_TO_CSTR(q, name, "pipe")
				&& is_compound(name) && (get_arity(name) == 1) && is_var(name+1)) {
				cell *ns = deref(q, name+1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				int n;
				if (!process_create_pipe(q, &file_actions, 2, false, false, &child_stderr_fd, &n))
					RETURN_CLEANUP(false);
				cell tmp;
				make_int(&tmp, n);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stderr") && !CMP_STRING_TO_CSTR(q, name, "pipe")
				&& is_compound(name) && (get_arity(name) == 2) && is_var(name+1)) {
				cell *ns = deref(q, name+1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				cell *opts = deref(q, name+2, name_ctx);
				pl_ctx opts_ctx = q->latest_ctx;
				bool binary = false;
				if (!process_create_pipe_opts(q, opts, opts_ctx, &binary))
					RETURN_CLEANUP(false);
				int n;
				if (!process_create_pipe(q, &file_actions, 2, false, binary, &child_stderr_fd, &n))
					RETURN_CLEANUP(false);
				cell tmp;
				make_int(&tmp, n);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, c, "stderr") && !CMP_STRING_TO_CSTR(q, name, "stream")) {
				FILE *fp = process_option_file(q, c, c_ctx, name, name_ctx, false, &ret);
				if (!fp) goto done;
				posix_spawn_file_actions_adddup2(&file_actions, fileno(fp), 2);
			} else
				RETURN_CLEANUP(throw_error(q, c, q->latest_ctx, "domain_error", "process_create_option"));
		} else
			RETURN_CLEANUP(throw_error(q, c, q->latest_ctx, "domain_error", "process_create_option"));

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	char *no_env[1] = {NULL};
	char **envp = !use_env ? TPL_ENVIRON : env.v ? env.v : no_env;

	if (found)
		ok = posix_spawn(&pid, filename, &file_actions, &attrp, (char * const*)arguments, (char * const*)envp);
	else
		ok = posix_spawnp(&pid, filename, &file_actions, &attrp, (char * const*)arguments, (char * const*)envp);

	spawned = true;

done:
	if (spawn_init) {
		posix_spawn_file_actions_destroy(&file_actions);
		posix_spawnattr_destroy(&attrp);
	}

	TPL_free(src);

	if (child_stdin_fd  != -1) close(child_stdin_fd);
	if (child_stdout_fd != -1) close(child_stdout_fd);
	if (child_stderr_fd != -1) close(child_stderr_fd);

	for (int i = 0; i < args; i++)
		TPL_free(arguments[i]);

	proc_env_clear(&env);
	TPL_free(env.v);

	if (!spawned)
		return ret;

	if (ok != 0)
		return throw_error(q, p1, p1_ctx, "system_error", found ? "posix_spawn" : "posix_spawnp");

	if (ppid) {
		cell tmp;
		make_uint(&tmp, pid);
		return unify(q, ppid, ppid_ctx, &tmp, q->st.cur_ctx);
	} else {
		waitpid(pid, NULL, 0);
	}

	return true;
}

#undef RETURN_CLEANUP

static bool bif_process_wait_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,list_or_nil);
	PROLOG_LIST_HANDLER(p3);
	bool poll = false;

	while (is_iso_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		cell *c = deref(q, h, p3_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1) && !CMP_STRING_TO_CSTR(q, c, "timeout")) {
			// As SWI does on Unix: infinite or any number, of which only zero does not wait, answering timeout if the
			// process is still running. The argument is deref'd, since timeout(T) bound elsewhere holds a var cell.

			cell *arg = deref(q, FIRST_ARG(c), c_ctx);
			pl_ctx arg_ctx = q->latest_ctx;

			if (is_var(arg))
				return throw_error(q, arg, arg_ctx, "instantiation_error", "timeout");

			if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "infinite"))
				poll = false;
			else if (is_number(arg))
				poll = (is_smallint(arg) && !get_smallint(arg)) || (is_float(arg) && (get_float(arg) == 0.0));
			else
				return throw_error(q, arg, arg_ctx, "type_error", "timeout");
		} else
			return throw_error(q, c, c_ctx, "domain_error", "process_wait_option");

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	// Waits in slices, as a read does (tpl_wait_fd()), so a time limit, Ctrl-C, thread_cancel/1 or thread_signal/2
	// is seen while the process runs. A blocking waitpid() saw none but the signal, whose SIGUSR2 brought it back
	// EINTR and failed the wait. As SWI does, a signal that throws abandons the wait and one that doesn't lets it
	// go on. A slice starts at 20us and grows by a quarter to 10ms, so a quick process is seen soon after it ends.

	GET_INT(pid, p1, 1, INT_MAX, "domain_error", "not_less_than_one", "representation_error", "int");
	int status = 0;
	long slice_us = 20;
	pid_t ok;

	while (!(ok = waitpid(pid, &status, WNOHANG)) && !poll) {
		if (interrupt_pending(q) && check_interrupt(q))
			return true;

		if (cancel_pending(q) || alert_pending(q))
			return throw_timeout(q);

		struct timespec tv = {0, slice_us * 1000};
		nanosleep(&tv, NULL);
		slice_us = slice_us < 8000 ? slice_us + slice_us / 4 + 1 : 10000;
	}

	if (poll && !ok) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "timeout"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (ok != pid)
		return false;

	cell *tmp = alloc_heap(q, 2);

	if ( WIFSIGNALED(status)) {
		int sig = WTERMSIG(status);
		make_struct(tmp+0, g_killed_s, 1, 1);
		make_uint(tmp+1, sig);
	} else {
		int code = WEXITSTATUS(status);
		make_struct(tmp+0, g_exit_s, 1, 1);
		make_uint(tmp+1, code);
	}

	return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
}

// As SWI, only a process's own id: kill() takes 0 and below for groups, and -1 for every process there is, which an id
// cut to an int could be.

static bool bif_process_kill_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_INT(pid, p1, 1, INT_MAX, "domain_error", "not_less_than_one", "representation_error", "int");
	GET_INT(sig, p2, INT_MIN, INT_MAX, "representation_error", "int", "representation_error", "int");
	kill(pid, sig);
	return true;
}

static bool bif_process_kill_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_INT(pid, p1, 1, INT_MAX, "domain_error", "not_less_than_one", "representation_error", "int");
	kill(pid, SIGKILL);
	return true;
}
#endif

#if TPL_PROCESS_CREATE && defined(_WIN32)

#include <io.h>

// Windows has no fork() or signals. A process is a HANDLE, kept against its pid until process_wait/3 has read its exit
// code, and process_kill/1,2 end it with TerminateProcess(), noting the signal so the wait answers killed(Sig) as on POSIX.

typedef struct win_proc_ {
	struct win_proc_ *next;
	HANDLE h;
	DWORD pid;
	int killed_sig;
} win_proc;

static win_proc *g_win_procs = NULL;
static SRWLOCK g_win_procs_lock = SRWLOCK_INIT;

static void win_proc_add(DWORD pid, HANDLE h)
{
	win_proc *wp = TPL_malloc(sizeof(win_proc));

	if (!wp) {
		CloseHandle(h);
		return;
	}

	wp->h = h;
	wp->pid = pid;
	wp->killed_sig = 0;
	AcquireSRWLockExclusive(&g_win_procs_lock);
	wp->next = g_win_procs;
	g_win_procs = wp;
	ReleaseSRWLockExclusive(&g_win_procs_lock);
}

// A handle of the caller's own: a copy of the kept one, so another thread's wait can't close it underneath. Only a kill
// opens any other process, as only one's own child can be waited for on POSIX, and only once.

static HANDLE win_proc_open(DWORD pid, DWORD access, bool any)
{
	HANDLE h = NULL;
	AcquireSRWLockShared(&g_win_procs_lock);

	for (win_proc *wp = g_win_procs; wp; wp = wp->next) {
		if (wp->pid == pid) {
			DuplicateHandle(GetCurrentProcess(), wp->h, GetCurrentProcess(), &h, 0, FALSE, DUPLICATE_SAME_ACCESS);
			break;
		}
	}

	ReleaseSRWLockShared(&g_win_procs_lock);
	return h ? h : any ? OpenProcess(access, FALSE, pid) : NULL;
}

static void win_proc_set_killed(DWORD pid, int sig)
{
	AcquireSRWLockExclusive(&g_win_procs_lock);

	for (win_proc *wp = g_win_procs; wp; wp = wp->next) {
		if (wp->pid == pid)
			wp->killed_sig = sig;
	}

	ReleaseSRWLockExclusive(&g_win_procs_lock);
}

// Forgets a waited-for process, answering the signal process_kill/1,2 ended it with, if any.

static int win_proc_remove(DWORD pid)
{
	int sig = 0;
	AcquireSRWLockExclusive(&g_win_procs_lock);

	for (win_proc **wpp = &g_win_procs; *wpp; wpp = &(*wpp)->next) {
		win_proc *wp = *wpp;

		if (wp->pid == pid) {
			*wpp = wp->next;
			sig = wp->killed_sig;
			CloseHandle(wp->h);
			TPL_free(wp);
			break;
		}
	}

	ReleaseSRWLockExclusive(&g_win_procs_lock);
	return sig;
}

// One argument quoted as the C runtime reads argv back from a command line: only backslashes before a quote are special.

static char *win_quote_arg(const char *arg)
{
	size_t len = strlen(arg);
	char *out = TPL_malloc(len * 2 + 3);

	if (!out)
		return NULL;

	if (*arg && !strpbrk(arg, " \t\n\v\"")) {
		memcpy(out, arg, len + 1);
		return out;
	}

	char *dst = out;
	*dst++ = '"';

	for (const char *s = arg; ; s++) {
		size_t slashes = 0;

		while (*s == '\\') {
			s++;
			slashes++;
		}

		if (!*s) {
			for (size_t i = 0; i < slashes * 2; i++)
				*dst++ = '\\';

			break;
		}

		for (size_t i = 0; i < ((*s == '"') ? slashes * 2 + 1 : slashes); i++)
			*dst++ = '\\';

		*dst++ = *s;
	}

	*dst++ = '"';
	*dst = '\0';
	return out;
}

static int win_env_cmp(const void *a, const void *b)
{
	return _stricmp(*(char**)a, *(char**)b);
}

// The double-NUL-terminated block CreateProcessA() takes, sorted as Windows keeps its own.

static char *win_env_block(proc_env *env)
{
	size_t len = 2;

	qsort(env->v, env->n, sizeof(char*), win_env_cmp);

	for (size_t i = 0; i < env->n; i++)
		len += strlen(env->v[i]) + 1;

	char *block = TPL_malloc(len), *dst = block;

	if (!block)
		return NULL;

	for (size_t i = 0; i < env->n; i++) {
		size_t n = strlen(env->v[i]) + 1;
		memcpy(dst, env->v[i], n);
		dst += n;
	}

	*dst++ = '\0';

	if (!env->n)
		*dst = '\0';

	return block;
}

static HANDLE win_inheritable(HANDLE h)
{
	HANDLE dup = NULL;

	if (!h || (h == INVALID_HANDLE_VALUE))
		return NULL;

	if (!DuplicateHandle(GetCurrentProcess(), h, GetCurrentProcess(), &dup, 0, TRUE, DUPLICATE_SAME_ACCESS))
		return NULL;

	return dup;
}

static HANDLE win_null(bool for_write)
{
	SECURITY_ATTRIBUTES sa = {sizeof(sa), NULL, TRUE};
	HANDLE h = CreateFileA("NUL", for_write ? GENERIC_WRITE : GENERIC_READ, FILE_SHARE_READ|FILE_SHARE_WRITE, &sa,
		OPEN_EXISTING, 0, NULL);
	return h == INVALID_HANDLE_VALUE ? NULL : h;
}

// A pipe whose far end goes to the child as stdin (to_child) or stdout/stderr, and whose near end becomes a new stream.
// Neither end is made inheritable here: only the child's copy is, and the handle list passes it to that child alone.

static bool win_pipe(query *q, bool to_child, bool binary, HANDLE *child_h, int *out_n)
{
	HANDLE rd, wr;

	if (!CreatePipe(&rd, &wr, NULL, 0)) {
		throw_error(q, q->st.instr, q->st.cur_ctx, "system_error", "CreatePipe");
		return false;
	}

	HANDLE ours = to_child ? wr : rd, theirs = to_child ? rd : wr;
	*child_h = win_inheritable(theirs);
	CloseHandle(theirs);
	int fd = *child_h ? _open_osfhandle((intptr_t)ours, (to_child ? _O_WRONLY : _O_RDONLY) | (binary ? _O_BINARY : _O_TEXT)) : -1;

	if (fd < 0) {
		CloseHandle(ours);
		throw_error(q, q->st.instr, q->st.cur_ctx, "system_error", "CreatePipe");
		return false;
	}

	int n = new_stream(q->pl);

	if (n < 0) {
		_close(fd);
		throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "too_many_streams");
		return false;
	}

	stream *str = &q->pl->streams[n];
	str->fp = _fdopen(fd, to_child ? (binary ? "wb" : "w") : (binary ? "rb" : "r"));

	if (!str->fp || !(str->mode = TPL_strdup(to_child ? "write" : "read"))) {
		if (!str->fp)
			_close(fd);

		unwind_stream(q, n);
		throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		return false;
	}

	str->fp_out = str->fp;
	str->is_pipe = true;
	str->binary = binary;
	*out_n = n;
	return true;
}

#define RETURN_CLEANUP(x) do { ret = (x); goto done; } while (0)

static bool bif_process_create_3(query *q)
{
	GET_FIRST_ARG(p1,atom_or_compound);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p3,list_or_nil);
	char *resolved;

	if (!resolve_process_exe(q, p1, p1_ctx, &resolved))
		return false;

	// Everything taken from here on is given back at done, on the way out of every path.

	HANDLE std_h[3] = {NULL, NULL, NULL};
	bool std_set[3] = {false, false, false};
	int our_n[3] = {-1, -1, -1};
	proc_env env = {0};
	bool use_env = false, detached = false, attempted = false, created = false, ret = true;
	char *cwd = NULL, *cmdline = NULL, *envblock = NULL, *arg;
	cell *ppid = NULL;
	pl_ctx ppid_ctx = 0;
	PROCESS_INFORMATION pi = {0};
	LPPROC_THREAD_ATTRIBUTE_LIST attrs = NULL;
	DWORD err = 0;
	SB(cmd);
	arg = resolved || end_text(q, &p1) ? win_quote_arg(resolved ? resolved : C_STR(q, p1)) : NULL;
	TPL_free(resolved);

	if (!arg)
		RETURN_CLEANUP(throw_error(q, p1, p1_ctx, "resource_error", "memory"));

	SB_strcat(cmd, arg);
	TPL_free(arg);
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		cell *c = deref(q, h, p2_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (!is_atom(c))
			RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "args"));

		if (!end_text(q, &c) || !(arg = win_quote_arg(C_STR(q, c))))
			RETURN_CLEANUP(throw_error(q, c, c_ctx, "resource_error", "memory"));

		SB_putchar(cmd, ' ');
		SB_strcat(cmd, arg);
		TPL_free(arg);
		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	PROLOG_LIST_HANDLER(p3);

	while (is_iso_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		cell *c = deref(q, h, p3_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (!is_compound(c) || (get_arity(c) != 1))
			RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "process_create_option"));

		cell *name = deref(q, c + 1, c_ctx);
		pl_ctx name_ctx = q->latest_ctx;
		int idx = !CMP_STRING_TO_CSTR(q, c, "stdin") ? 0 : !CMP_STRING_TO_CSTR(q, c, "stdout") ? 1
			: !CMP_STRING_TO_CSTR(q, c, "stderr") ? 2 : -1;

		if (!CMP_STRING_TO_CSTR(q, c, "process") || !CMP_STRING_TO_CSTR(q, c, "pid")) {
			ppid = name;
			ppid_ctx = name_ctx;
		} else if (!CMP_STRING_TO_CSTR(q, c, "detached")) {
			detached = is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "true");
		} else if (!CMP_STRING_TO_CSTR(q, c, "cwd") && is_atom(name)) {
			TPL_free(cwd);

			if (!(cwd = DUP_STRING(q, name)))
				RETURN_CLEANUP(throw_error(q, c, c_ctx, "resource_error", "memory"));
		} else if ((!CMP_STRING_TO_CSTR(q, c, "env") || !CMP_STRING_TO_CSTR(q, c, "environment")) && is_list_or_nil(name)) {
			if (!proc_env_option(q, &env, &use_env, !CMP_STRING_TO_CSTR(q, c, "env"), name, name_ctx))
				RETURN_CLEANUP(throw_error(q, c, c_ctx, "resource_error", "memory"));
		} else if ((idx >= 0) && (is_atom(name) || is_compound(name))) {
			HANDLE hh = NULL;

			if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "std")) {
				hh = win_inheritable(GetStdHandle(idx == 0 ? STD_INPUT_HANDLE : idx == 1 ? STD_OUTPUT_HANDLE : STD_ERROR_HANDLE));
			} else if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "null")) {
				hh = win_null(idx != 0);
			} else if (!CMP_STRING_TO_CSTR(q, name, "pipe") && ((get_arity(name) == 1) || (get_arity(name) == 2))) {
				cell *ns = deref(q, name + 1, name_ctx);
				pl_ctx ns_ctx = q->latest_ctx;
				bool binary = false;

				if (!is_var(ns))
					RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "process_create_option"));

				if (get_arity(name) == 2) {
					cell *opts = deref(q, name + 1 + name[1].num_cells, name_ctx);

					if (!process_create_pipe_opts(q, opts, q->latest_ctx, &binary))
						RETURN_CLEANUP(false);
				}

				if (our_n[idx] >= 0)
					RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "process_create_option"));

				if (!win_pipe(q, idx == 0, binary, &hh, &our_n[idx]))
					RETURN_CLEANUP(false);

				cell tmp;
				make_int(&tmp, our_n[idx]);
				tmp.flags |= FLAG_INT_STREAM;
				unify(q, ns, ns_ctx, &tmp, q->st.cur_ctx);
			} else if (!CMP_STRING_TO_CSTR(q, name, "stream") && (get_arity(name) == 1)) {
				cell *ns = deref(q, name + 1, name_ctx);
				int n = get_stream(q, ns);

				if (n < 0)
					RETURN_CLEANUP(throw_error(q, ns, q->latest_ctx, "existence_error", "stream"));

				FILE *fp = idx == 0 ? q->pl->streams[n].fp_in : q->pl->streams[n].fp_out;

				if (!fp)
					RETURN_CLEANUP(throw_error(q, ns, q->latest_ctx, "permission_error", idx == 0 ? "input,stream" : "output,stream"));

				if (idx)
					tpl_flush(&q->pl->streams[n]);

				hh = win_inheritable((HANDLE)_get_osfhandle(_fileno(fp)));
			} else
				RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "process_create_option"));

			if (std_h[idx])
				CloseHandle(std_h[idx]);

			std_h[idx] = hh;
			std_set[idx] = true;
		} else
			RETURN_CLEANUP(throw_error(q, c, c_ctx, "domain_error", "process_create_option"));

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	// Anything not given, or with no handle to give (no console), is this process's own, else the null device.

	for (int i = 0; i < 3; i++) {
		if (!std_set[i])
			std_h[i] = win_inheritable(GetStdHandle(i == 0 ? STD_INPUT_HANDLE : i == 1 ? STD_OUTPUT_HANDLE : STD_ERROR_HANDLE));

		if (!std_h[i])
			std_h[i] = win_null(i != 0);
	}

	if (use_env && !(envblock = win_env_block(&env)))
		RETURN_CLEANUP(throw_error(q, p3, p3_ctx, "resource_error", "memory"));

	// The handle list keeps the child from inheriting every inheritable handle this process holds, our ends of
	// other pipes included, which would leave it never seeing end of file on one (#1153).

	HANDLE list[3];
	int listed = 0;

	for (int i = 0; i < 3; i++) {
		if (std_h[i])
			list[listed++] = std_h[i];
	}

	SIZE_T size = 0;
	InitializeProcThreadAttributeList(NULL, 1, 0, &size);

	if (!(attrs = TPL_malloc(size)) || !InitializeProcThreadAttributeList(attrs, 1, 0, &size)) {
		TPL_free(attrs);
		attrs = NULL;
		RETURN_CLEANUP(throw_error(q, p1, p1_ctx, "resource_error", "memory"));
	}

	if (!UpdateProcThreadAttribute(attrs, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, list, listed * sizeof(HANDLE), NULL, NULL))
		RETURN_CLEANUP(throw_error(q, p1, p1_ctx, "system_error", "UpdateProcThreadAttribute"));

	STARTUPINFOEXA si;
	memset(&si, 0, sizeof(si));
	si.StartupInfo.cb = sizeof(si);
	si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
	si.StartupInfo.hStdInput = std_h[0];
	si.StartupInfo.hStdOutput = std_h[1];
	si.StartupInfo.hStdError = std_h[2];
	si.lpAttributeList = attrs;
	DWORD flags = EXTENDED_STARTUPINFO_PRESENT | (detached ? (CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS) : 0);

	if (!(cmdline = TPL_strdup(SB_cstr(cmd))))
		RETURN_CLEANUP(throw_error(q, p1, p1_ctx, "resource_error", "memory"));

	fflush(stdout);
	fflush(stderr);
	attempted = true;
	created = CreateProcessA(NULL, cmdline, NULL, NULL, TRUE, flags, envblock, cwd, &si.StartupInfo, &pi);
	err = GetLastError();

done:
	for (int i = 0; i < 3; i++) {
		if (std_h[i])
			CloseHandle(std_h[i]);
	}

	if (attrs) {
		DeleteProcThreadAttributeList(attrs);
		TPL_free(attrs);
	}

	proc_env_clear(&env);
	TPL_free(env.v);
	TPL_free(envblock);
	TPL_free(cwd);
	TPL_free(cmdline);
	SB_free(cmd);

	// Our ends of pipes go too when there is no child to talk to.

	for (int i = 0; i < 3; i++) {
		if (our_n[i] < 0)
			continue;

		if (created)
			stream_ready(&q->pl->streams[our_n[i]]);
		else
			unwind_stream(q, our_n[i]);
	}

	if (!attempted)
		return ret;

	if (!created)
		return throw_error(q, p1, p1_ctx, err == ERROR_FILE_NOT_FOUND ? "existence_error" : "system_error",
			err == ERROR_FILE_NOT_FOUND ? "source_sink" : "CreateProcess");

	CloseHandle(pi.hThread);

	if (ppid) {
		win_proc_add(pi.dwProcessId, pi.hProcess);
		cell tmp;
		make_uint(&tmp, pi.dwProcessId);
		return unify(q, ppid, ppid_ctx, &tmp, q->st.cur_ctx);
	}

	WaitForSingleObject(pi.hProcess, INFINITE);
	CloseHandle(pi.hProcess);
	return true;
}

#undef RETURN_CLEANUP

static bool bif_process_wait_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,list_or_nil);
	PROLOG_LIST_HANDLER(p3);
	bool poll = false;

	while (is_iso_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		cell *c = deref(q, h, p3_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1) && !CMP_STRING_TO_CSTR(q, c, "timeout")) {
			cell *arg = deref(q, FIRST_ARG(c), c_ctx);
			pl_ctx arg_ctx = q->latest_ctx;

			if (is_var(arg))
				return throw_error(q, arg, arg_ctx, "instantiation_error", "timeout");

			if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "infinite"))
				poll = false;
			else if (is_number(arg))
				poll = (is_smallint(arg) && !get_smallint(arg)) || (is_float(arg) && (get_float(arg) == 0.0));
			else
				return throw_error(q, arg, arg_ctx, "type_error", "timeout");
		} else
			return throw_error(q, c, c_ctx, "domain_error", "process_wait_option");

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	// Waits in slices as the POSIX version does, so Ctrl-C, thread_cancel/1 and thread_signal/2 are seen meanwhile.

	GET_INT(id, p1, 1, UINT32_MAX, "domain_error", "not_less_than_one", "representation_error", "int");
	DWORD pid = (DWORD)id, r, slice_ms = 1;
	HANDLE h = win_proc_open(pid, SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, false);

	if (!h)
		return false;

	while (((r = WaitForSingleObject(h, poll ? 0 : slice_ms)) == WAIT_TIMEOUT) && !poll) {
		if (interrupt_pending(q) && check_interrupt(q)) {
			CloseHandle(h);
			return true;
		}

		if (cancel_pending(q) || alert_pending(q)) {
			CloseHandle(h);
			return throw_timeout(q);
		}

		slice_ms = slice_ms < 10 ? slice_ms + 1 : 10;
	}

	if (r == WAIT_TIMEOUT) {
		CloseHandle(h);
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "timeout"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	DWORD code = 0;
	bool got = (r == WAIT_OBJECT_0) && GetExitCodeProcess(h, &code);
	CloseHandle(h);

	if (!got)
		return false;

	int sig = win_proc_remove(pid);
	cell *tmp = alloc_heap(q, 2);
	CHECKED(tmp);

	if (sig) {
		make_struct(tmp+0, g_killed_s, 1, 1);
		make_uint(tmp+1, sig);
	} else {
		make_struct(tmp+0, g_exit_s, 1, 1);
		make_uint(tmp+1, code);
	}

	return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
}

// Signal 0 only asks whether the process is there, as kill() takes it; any other ends it, exiting 128+Sig as a shell
// reports a signal. Failures pass silently, as kill()'s do in the POSIX version.

static bool win_process_kill(DWORD pid, int sig)
{
	HANDLE h = win_proc_open(pid, PROCESS_TERMINATE, true);

	if (!h)
		return true;

	if (sig) {
		win_proc_set_killed(pid, sig);

		if (!TerminateProcess(h, 128 + sig))
			win_proc_set_killed(pid, 0);
	}

	CloseHandle(h);
	return true;
}

static bool bif_process_kill_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_INT(pid, p1, 1, UINT32_MAX, "domain_error", "not_less_than_one", "representation_error", "int");
	GET_INT(sig, p2, INT_MIN, INT_MAX, "representation_error", "int", "representation_error", "int");
	return win_process_kill(pid, sig);
}

static bool bif_process_kill_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_INT(pid, p1, 1, UINT32_MAX, "domain_error", "not_less_than_one", "representation_error", "int");
	return win_process_kill(pid, 9);
}
#endif

builtins g_os_bifs[] =
{
	{"shell", 1, bif_shell_1, "+atom", false, false, BLAH},
	{"shell", 2, bif_shell_2, "+atom,-integer", false, false, BLAH},
	{"getenv", 2, bif_getenv_2, "+atom,-atom", false, false, BLAH},
	{"setenv", 2, bif_setenv_2, "+atom,+atom", false, false, BLAH},
	{"unsetenv", 1, bif_unsetenv_1, "+atom", false, false, BLAH},
	{"sleep", 1, bif_sleep_1, "+number", false, false, BLAH},
	{"now", 1, bif_now_1, "-integer", false, false, BLAH},
	{"time", 1, bif_time_1, ":callable", false, false, BLAH},
	{"get_time", 1, bif_get_time_1, "-float", false, false, BLAH},
	{"$monotonic_time", 1, bif_sys_monotonic_time_1, "-float", false, false, BLAH},
	{"cpu_time", 1, bif_cpu_time_1, "-integer", false, false, BLAH},
	{"wall_time", 1, bif_wall_time_1, "-integer", false, false, BLAH},
	{"date_time", 6, bif_date_time_6, "-integer,-integer,-integer,-integer,-integer,-integer", false, false, BLAH},
	{"date_time", 7, bif_date_time_7, "-integer,-integer,-integer,-integer,-integer,-integer,-integer", false, false, BLAH},
	{"busy", 1, bif_busy_1, "+integer", false, false, BLAH},
	{"get_unbuffered_code", 1, bif_get_unbuffered_code_1, "?integer", false, false, BLAH},
	{"get_unbuffered_char", 1, bif_get_unbuffered_char_1, "?character", false, false, BLAH},

#if !defined(_WIN32) && !defined(__wasi__)
	{"$tty_size", 2, bif_sys_tty_size_2, "-integer,-integer", false, false, BLAH},
#endif

#if TPL_PROCESS_CREATE
	{"process_create", 3, bif_process_create_3, "+source_sink,+list,+list", false, false, BLAH},
	{"$process_wait", 3, bif_process_wait_3, "+integer,-term,+list", false, false, BLAH},
	{"process_kill", 2, bif_process_kill_2, "+integer,+integer", false, false, BLAH},
	{"process_kill", 1, bif_process_kill_1, "+integer", false, false, BLAH},
#endif

#if !defined(_WIN32) && !defined(__wasi__)
	{"popen", 4, bif_popen_4, "+source_sink,+atom,--stream,+list", false, false, BLAH},
	{"pclose", 1, bif_pclose_1, "+stream", false, false, BLAH},
#endif

	{"$alarm", 2, bif_sys_alarm_2, "+integer,-integer", false, false, BLAH},
	{"$timer", 0, bif_sys_timer_0, NULL, false, false, BLAH},
	{"$elapsed", 0, bif_sys_elapsed_0, NULL, false, false, BLAH},

	{0}
};
