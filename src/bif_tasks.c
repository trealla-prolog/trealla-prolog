#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>
#include <sys/stat.h>

#include "tpl_features.h"
#include "files.h"
#include "module.h"
#include "query.h"

#if TPL_FREESTANDING
#include "platform/platform.h"
static void msleep(int ms)
{
	uint64_t until = tpl_platform_monotonic_usec() + (uint64_t)ms * 1000u;

	while (tpl_platform_monotonic_usec() < until)
		tpl_platform_idle_until(until);
}
#elif defined(_WIN32)
#include <windows.h>
#define msleep Sleep
#else
static void msleep(int ms)
{
	struct timespec tv = {0};
	tv.tv_sec = (ms) / 1000;
	tv.tv_nsec = ((ms) % 1000) * 1000 * 1000;
	nanosleep(&tv, &tv);
}
#endif

// Park a task on a descriptor where there are poll() and a self-pipe. Windows has neither, and a waiting
// select() there holds a socket against other threads' writes, so its tasks retry on the timer instead.

#if TPL_FEATURE_NETWORK && !defined(_WIN32) && !defined(__wasi__)
#define USE_POLL 1
#include <poll.h>
#include <fcntl.h>
#include <unistd.h>
#endif

// Longest we sleep in one go.
//
// Where a signal breaks the sleep this only bounds how long an interrupt
// can go unnoticed, and can afford to be generous: SIGINT and the
// SIGALRM behind an expiring alarm both cut poll() and nanosleep() short
// with EINTR, so neither waits this out.
//
// Timeouts are polled rather than signalled, so nothing cuts this sleep
// short on their behalf. That used to force the cap down to 5ms, which
// made every idle scheduler wake two hundred times a second just in
// case. sched_wait() now asks next_alarm_delay() and sleeps exactly
// until the nearest deadline instead, so the cap is back to bounding
// interrupt latency and nothing else.

#define SCHED_MAX_SLEEP_MS 250

// A task parked on a descriptor also carries a deadline, so that a
// wakeup we somehow miss costs latency rather than a hang.

#define SCHED_IO_BACKSTOP_MS 1000

// Only tasks, and WASI top-level queries, can yield; anything else carries on.

static bool can_yield(const query *q)
{
#ifdef __wasi__
	return q->is_task || q->pl->is_query;
#else
	return q->is_task;
#endif
}

bool do_yield(query *q, int msecs)
{
	if (!can_yield(q))
		return true;

	CHECKED(push_choice(q));
	q->yield_at = 0;
	q->yielded = true;
	q->tmo_msecs = monotonic_time_in_usec() / 1000;
	q->tmo_msecs += msecs > 0 ? msecs : 1;
	return false;
}

bool do_yield_then(query *q, bool status)
{
	if (!can_yield(q))
		return true;

	// Push a choice point with the same result as the goal we hijacked
	// With that we can continue as if the yield didn't happen
	// Pushed first: a caught resource error must not leave the query marked yielded.
	CHECKED(push_choice(q));
	choice *ch = GET_CURR_CHOICE();

	if (status)
		ch->succeed_on_retry = true;
	else
		ch->fail_on_retry = true;

	// A task goes back on the ready queue, and retries: sched_run() resumes with plain start(), which would rerun the goal.

	q->yield_at = 0;
	q->yielded = true;
	q->tmo_msecs = q->is_task ? 0 : monotonic_time_in_usec() / 1000 + 1;
	q->retry = QUERY_RETRY;
	return false;
}

// task_yield/0 means "let the others have a turn", not "sleep for a bit", so
// it asks for no deadline at all and the scheduler puts the task back on
// the ready queue as it stands.
//
// That zero deadline is the whole trick: sched_park() only reaches the
// timer heap for a deadline still in the future, so a zero goes
// straight back on the ready queue.

bool do_yield_now(query *q)
{
	if (!can_yield(q))
		return true;

	CHECKED(push_choice(q));
	q->yield_at = 0;
	q->yielded = true;
	q->tmo_msecs = 0;
	return false;
}

// A slice up before the goal at q->st.instr, as in a loop that calls no builtin: the goal runs afresh on resuming.

bool do_yield_before(query *q)
{
	if (!can_yield(q))
		return true;

	CHECKED(push_choice(q));
	GET_CURR_CHOICE()->rerun_on_retry = true;
	q->total_goals--;									// counted again when it runs
	q->yield_at = 0;
	q->yielded = true;
	q->tmo_msecs = q->is_task ? 0 : monotonic_time_in_usec() / 1000 + 1;
	q->retry = QUERY_RETRY;
	return false;
}

// The goal trap carries the check, so a slice is up at any goal and not only after a builtin.

void do_yield_at(query *q, unsigned int time_in_ms)
{
	if (!can_yield(q))
		return;

	q->yield_at = monotonic_time_in_usec() / 1000;		// a clock change must not stretch or cut a slice
	q->yield_at += time_in_ms > 0 ? time_in_ms : 1;
	q->goal_trap |= TRAP_SLICE;
}

// Yield knowing what we are actually waiting for, so the scheduler can
// poll() the descriptor instead of retrying us on a timer.
//
// Two conditions have to hold for the descriptor to mean anything. The
// kernel must have said EAGAIN, which tells us the read really did
// reach it - so the stream's buffer above it is empty and poll() is not
// answering about the wrong buffer. And a read must not be of TLS,
// which keeps decrypted bytes of its own that poll() cannot see. Any
// other reason for stopping - a reset peer says ECONNRESET, and poll()
// then reports nothing readable at all - goes back on the retry timer,
// where a doomed read costs a millisecond rather than the backstop.

static bool yield_on_stream(query *q, stream *str, bool is_write, int cap_ms)
{
#if USE_POLL
	str = stream_base(str);
	bool would_block = (errno == EAGAIN) || (errno == EWOULDBLOCK);

	if (would_block && q->is_task && str->is_socket && (is_write || !str->ssl)) {
		FILE *fp = is_write ? str->fp_out : str->fp_in;
		int fd = fp ? fileno(fp) : -1;

		if (fd >= 0) {
			q->wait_fd = fd;
			q->wait_events = is_write ? POLLOUT : POLLIN;
			q->waiting_io = true;
			return do_yield(q, cap_ms < SCHED_IO_BACKSTOP_MS ? cap_ms : SCHED_IO_BACKSTOP_MS);
		}
	}
#else
	(void)str;
	(void)is_write;
#endif

	return do_yield(q, 1);
}

bool do_yield_on_stream(query *q, stream *str, bool is_write)
{
	return yield_on_stream(q, str, is_write, SCHED_IO_BACKSTOP_MS);
}

// The same for a read, bounded by the stream's timeout(_). A parked task
// comes back to the read from the top, so the deadline lives on the
// query, as task_recv/2's does, set when the read starts and kept while
// q->retry says it is that read come round again. Input arriving starts
// the clock afresh, as a wait in tpl_wait_fd() does. A read that times
// out drops what it had read so far, as the non-task reads do.

bool do_yield_on_read(query *q, stream *str)
{
	if (!q->is_task || (str->timeout_ms < 0))
		return do_yield_on_stream(q, str, false);

	uint64_t now = monotonic_time_in_usec() / 1000;

	if (!q->retry || q->io_ready)
		q->io_deadline = now + str->timeout_ms;

	q->io_ready = false;

	if (now >= q->io_deadline) {
		if (str->data_owner == q) {
			TPL_free(str->data);
			str->data = NULL;
		}

		TPL_free(str->line_part);
		str->line_part = NULL;
		str->line_part_len = 0;

		str->timed_out = true;
		return throw_read_timeout(q, str);
	}

	return yield_on_stream(q, str, false, (int)(q->io_deadline - now));
}

// The scheduler holds every task in exactly one of three places: the
// ready FIFO (runnable now), the timer heap (waiting on a deadline), or
// the io list (parked on a descriptor). q->tasks stays the registry of
// all of them, and remains what query_destroy() tears down.
//
// Its deadlines, and a receive's, are ms on the monotonic clock, so a change of the wall clock moves none.

#define TASK_ID_SEQ_BITS 40
#define TASK_ID_SEQ_MASK ((UINT64_C(1) << TASK_ID_SEQ_BITS) - 1)

// Seqs run from 1 to this, then wrap; capped at UINTPTR_MAX so a seq is a whole skiplist key on 32 bits.
#ifndef TASK_SEQ_LIMIT
#define TASK_SEQ_LIMIT ((uint64_t)UINTPTR_MAX < TASK_ID_SEQ_MASK ? (uint64_t)UINTPTR_MAX : TASK_ID_SEQ_MASK)
#endif

typedef struct task_msg_ {
	lnode hdr;						// must be first
	uint64_t seq;					// numbered as posted, so a receive passes over those it has tried
	uint64_t from_qid;
	cell c[];
} task_msg;

// A timer of actor_send_after/4 to a Pid: a due time and a message, kept on
// the scheduler of the thread that set it, so it costs what the message does.

typedef struct msg_timer_ msg_timer;

struct msg_timer_ {
	uint64_t due_us, ref, target;
	msg_timer *next;					// on the list of due ones sched_step() delivers
	task_msg *m;
	unsigned heap_idx;
#if TPL_FEATURE_NODES
	unsigned sandbox;					// its setter's, so a sandboxed task cancels only its own sandbox's
	uint64_t setter;					// a sandbox's setting task, whose end drops it
#endif
};

enum {
	SCHED_READY = 0,					// a calloc'd query starts out here
	SCHED_TIMER,
	SCHED_IO,
	SCHED_HELD							// made by '$task_create_actor', on no queue till '$task_release'
};

struct scheduler_ {
	query *ready_head, *ready_tail;
	query *io_head;
	query **timers;						// min-heap keyed on tmo_msecs
	unsigned timers_used, timers_size;
	msg_timer **mtimers;				// min-heap keyed on due_us, then the order set
	unsigned mtimers_used, mtimers_size;
	skiplist *mtimer_seqs;				// a ref's seq to its timer, for a cancel
	uint64_t last_poll;					// when we last looked at the descriptors
#if USE_POLL
	struct pollfd *pfds;				// scratch for one poll() call
	query **pfd_owners;					// ... and who each entry belongs to
	unsigned pfds_size;

	// Self-pipe, so a thread that is not the owner can cut short a
	// sleep it is in - having just promoted one of its parked tasks.
	// The read end sits in every poll() set.

	int wake_fd[2];						// [0] read, [1] write; -1 if unavailable
	pl_atomic bool wake_pending;		// a byte is already in flight
#endif

	// Only the owning thread ever runs the scheduler, so the pollfd
	// scratch above stays single-writer. What other threads do is
	// *promote*: move one of these queues' tasks to ready when a message
	// it was parked on arrives. This guards exactly that - the ready
	// list, the timer heap, the io list, and the sched_where/heap_idx
	// each task carries saying which one it is on.
	//
	// Never held across start() or poll(). The first would serialise
	// what the pool exists to parallelise; the second would block.

	lock guard;
	bool guard_init;
};

static void sched_lock(scheduler *s)
{
	if (s->guard_init)
		acquire_lock(&s->guard);
}

static void sched_unlock(scheduler *s)
{
	if (s->guard_init)
		release_lock(&s->guard);
}

static void pop_task(query *q, query *task);

// There is one scheduler per prolog instance, not one per query that
// happened to spawn something. Ownership is tracked separately: a task
// stays on its spawner's q->tasks registry, and every query on the
// chain above it counts it in num_subtasks. So the scheduler answers
// "what can run", and the registry answers "whose is it" - which is
// what lets task_wait/0 mean "until my own work is done" while the queues
// themselves are shared.

// Which scheduler a query's tasks belong to: the one on its thread
// object. Tasks inherit thread_ptr from whoever spawned them, so a task
// of a thread's query lands on that thread's queues rather than the
// main thread's.

// Originally only ever called by a thread lazily creating its own
// scheduler (push_task(), below - single-writer, no race possible).
// task_send/2 broke that invariant: it needs the *target's* scheduler from
// whatever thread happens to be sending, which may be the first thing
// to touch that target's scheduler at all.
//
// That used to be settled by taking prolog_lock() for the whole
// function, which put a process-wide mutex on the hottest path there
// is: every task create, send, recv, wait and destroy calls this, so
// samples/skynet.pl was paying six or seven acquisitions of one
// global lock per task, and four threads spent 27% more instructions
// than one to finish in the same wall time. The lock was only ever
// guarding the lazy allocation below, which happens once per thread
// and never again, so it is double-checked instead: an atomic read of
// an already-created scheduler on the fast path, the lock only on the
// one call per thread that finds none.

static scheduler *sched_get(query *q)
{
	thread *t = get_self_query(q);
	scheduler *s = t->sched;

	if (s)
		return s;

	const bool mt = q->pl->is_multithreaded;

	if (mt)
		prolog_lock(q->pl);

	// Re-check under the lock: two threads can arrive here at once,
	// and only the first may allocate.

	// Built complete in a local and published last, not assigned to
	// t->sched and filled in afterwards: the fast path above reads that
	// pointer with no lock, so a half-initialised scheduler - a guard
	// not yet init_lock()'d - must never be reachable through it.

	if (!t->sched) {
		scheduler *ns = TPL_calloc(1, sizeof(scheduler));

		if (ns) {
			init_lock(&ns->guard);
			ns->guard_init = true;
#if USE_POLL
			if (tpl_pipe(ns->wake_fd) == 0) {
				fcntl(ns->wake_fd[0], F_SETFL, fcntl(ns->wake_fd[0], F_GETFL, 0) | O_NONBLOCK);
				fcntl(ns->wake_fd[1], F_SETFL, fcntl(ns->wake_fd[1], F_GETFL, 0) | O_NONBLOCK);
			} else
				ns->wake_fd[0] = ns->wake_fd[1] = -1;
#endif
			pl_publish_barrier();
			t->sched = ns;
		}
	}

	s = t->sched;

	if (mt)
		prolog_unlock(q->pl);

	return s;
}

// Cut short a sleep the owning thread is in. Safe from any thread, and
// cheap when it is not sleeping: one byte, at most one in flight.

void sched_wake(thread *t)
{
#if USE_POLL
	scheduler *s = t->sched;

	if (!s || (s->wake_fd[1] < 0) || s->wake_pending)
		return;

	s->wake_pending = true;
	const char c = 1;

	if (write(s->wake_fd[1], &c, 1) != 1)
		s->wake_pending = false;
#else
	(void)t;
#endif
}

void sched_destroy(thread *t)
{
	if (!t->sched)
		return;

	sched_drop_timers(t);
	TPL_free(t->sched->timers);
#if USE_POLL
	TPL_free(t->sched->pfds);
	TPL_free(t->sched->pfd_owners);

	if (t->sched->wake_fd[0] >= 0) close(t->sched->wake_fd[0]);
	if (t->sched->wake_fd[1] >= 0) close(t->sched->wake_fd[1]);
#endif

	if (t->sched->guard_init)
		deinit_lock(&t->sched->guard);

	TPL_free(t->sched);
	t->sched = NULL;
}

static void heap_swap(scheduler *s, unsigned a, unsigned b)
{
	query *tmp = s->timers[a];
	s->timers[a] = s->timers[b];
	s->timers[b] = tmp;
	s->timers[a]->heap_idx = a;
	s->timers[b]->heap_idx = b;
}

static void heap_up(scheduler *s, unsigned i)
{
	while (i && (s->timers[(i-1)/2]->tmo_msecs > s->timers[i]->tmo_msecs)) {
		heap_swap(s, i, (i-1)/2);
		i = (i-1) / 2;
	}
}

static void heap_down(scheduler *s, unsigned i)
{
	while (true) {
		unsigned l = (2*i) + 1, r = l + 1, min = i;

		if ((l < s->timers_used) && (s->timers[l]->tmo_msecs < s->timers[min]->tmo_msecs))
			min = l;

		if ((r < s->timers_used) && (s->timers[r]->tmo_msecs < s->timers[min]->tmo_msecs))
			min = r;

		if (min == i)
			break;

		heap_swap(s, i, min);
		i = min;
	}
}

static bool heap_push(scheduler *s, query *task)
{
	if (s->timers_used == s->timers_size) {
		unsigned size = s->timers_size ? s->timers_size * 2 : 8;
		query **timers = TPL_realloc(s->timers, size * sizeof(query*));

		if (!timers)
			return false;

		s->timers = timers;
		s->timers_size = size;
	}

	s->timers[s->timers_used] = task;
	task->heap_idx = s->timers_used++;
	task->sched_where = SCHED_TIMER;
	heap_up(s, task->heap_idx);
	return true;
}

static void heap_remove(scheduler *s, unsigned i)
{
	s->timers_used--;

	if (i != s->timers_used) {
		s->timers[i] = s->timers[s->timers_used];
		s->timers[i]->heap_idx = i;
		heap_down(s, i);
		heap_up(s, i);
	}
}

static bool mheap_before(const msg_timer *a, const msg_timer *b)
{
	return (a->due_us < b->due_us) || ((a->due_us == b->due_us) && (a->ref < b->ref));
}

static void mheap_swap(scheduler *s, unsigned a, unsigned b)
{
	msg_timer *tmp = s->mtimers[a];
	s->mtimers[a] = s->mtimers[b];
	s->mtimers[b] = tmp;
	s->mtimers[a]->heap_idx = a;
	s->mtimers[b]->heap_idx = b;
}

static void mheap_up(scheduler *s, unsigned i)
{
	while (i && mheap_before(s->mtimers[i], s->mtimers[(i-1)/2])) {
		mheap_swap(s, i, (i-1)/2);
		i = (i-1) / 2;
	}
}

static void mheap_down(scheduler *s, unsigned i)
{
	while (true) {
		unsigned l = (2*i) + 1, r = l + 1, min = i;

		if ((l < s->mtimers_used) && mheap_before(s->mtimers[l], s->mtimers[min]))
			min = l;

		if ((r < s->mtimers_used) && mheap_before(s->mtimers[r], s->mtimers[min]))
			min = r;

		if (min == i)
			break;

		mheap_swap(s, i, min);
		i = min;
	}
}

static bool mheap_push(scheduler *s, msg_timer *mt)
{
	if (s->mtimers_used == s->mtimers_size) {
		unsigned size = s->mtimers_size ? s->mtimers_size * 2 : 8;
		msg_timer **mtimers = TPL_realloc(s->mtimers, size * sizeof(msg_timer*));

		if (!mtimers)
			return false;

		s->mtimers = mtimers;
		s->mtimers_size = size;
	}

	s->mtimers[s->mtimers_used] = mt;
	mt->heap_idx = s->mtimers_used++;
	mheap_up(s, mt->heap_idx);
	return true;
}

static void mheap_remove(scheduler *s, unsigned i)
{
	s->mtimers_used--;

	if (i != s->mtimers_used) {
		s->mtimers[i] = s->mtimers[s->mtimers_used];
		s->mtimers[i]->heap_idx = i;
		mheap_down(s, i);
		mheap_up(s, i);
	}
}

static void free_msg(task_msg *m)
{
	unshare_cells(m->c, m->c->num_cells);
	TPL_free(m);
}

static void free_msg_timer(msg_timer *mt)
{
	free_msg(mt->m);
	TPL_free(mt);
}

// A thread's timers end with it, as the tasks they used to be did.

void sched_drop_timers(thread *t)
{
	scheduler *s = t->sched;

	if (!s)
		return;

	sched_lock(s);
	msg_timer **mtimers = s->mtimers;
	unsigned n = s->mtimers_used;
	s->mtimers = NULL;
	s->mtimers_used = s->mtimers_size = 0;

	if (s->mtimer_seqs) {
		sl_destroy(s->mtimer_seqs);
		s->mtimer_seqs = NULL;
	}

	sched_unlock(s);

	for (unsigned i = 0; i < n; i++)
		free_msg_timer(mtimers[i]);

	TPL_free(mtimers);
}

// Take the timers due by now off the heap, in the order they go.

static msg_timer *take_due_timers(scheduler *s, uint64_t now_us)
{
	msg_timer *head = NULL, **tail = &head;

	while (s->mtimers_used && (s->mtimers[0]->due_us <= now_us)) {
		msg_timer *mt = s->mtimers[0];
		mheap_remove(s, 0);
		sl_del(s->mtimer_seqs, (const void*)(uintptr_t)(mt->ref & TASK_ID_SEQ_MASK));
		mt->next = NULL;
		*tail = mt;
		tail = &mt->next;
	}

	return head;
}

static bool post_msg(thread *owner, uint64_t task_id, task_msg *m);

// Send what take_due_timers() took. A target that has ended drops its message, as a send to it does.

static void post_due_timers(query *q, msg_timer *mt)
{
	while (mt) {
		msg_timer *next = mt->next;
		thread *owner = find_task_owner(q, mt->target);

		if (!owner || !post_msg(owner, mt->target, mt->m))
			free_msg(mt->m);

		TPL_free(mt);
		mt = next;
	}
}

static void sched_ready_push(scheduler *s, query *task)
{
	task->sched_where = SCHED_READY;
	task->sched_next = NULL;
	task->sched_prev = s->ready_tail;
	task->waiting_io = false;

	if (s->ready_tail)
		s->ready_tail->sched_next = task;
	else
		s->ready_head = task;

	s->ready_tail = task;
}

static query *sched_ready_pop(scheduler *s)
{
	query *task = s->ready_head;

	if (!task)
		return NULL;

	s->ready_head = task->sched_next;

	if (s->ready_head)
		s->ready_head->sched_prev = NULL;
	else
		s->ready_tail = NULL;

	task->sched_next = NULL;
	return task;
}

// Take a task off whichever queue it is on, in constant time: sched_release() does it for every task of a query going away.

static void sched_unlink(scheduler *s, query *task)
{
	if (task->sched_where == SCHED_HELD)
		return;

	if (task->sched_where == SCHED_TIMER) {
		heap_remove(s, task->heap_idx);
		return;
	}

	query **head = task->sched_where == SCHED_IO ? &s->io_head : &s->ready_head;

	if (!task->sched_prev && (*head != task))
		return;									// on neither: running, or taken off already

	if (task->sched_prev)
		task->sched_prev->sched_next = task->sched_next;
	else
		*head = task->sched_next;

	if (task->sched_next)
		task->sched_next->sched_prev = task->sched_prev;
	else if (head == &s->ready_head)
		s->ready_tail = task->sched_prev;

	task->sched_next = task->sched_prev = NULL;
}

// Move a task that was parked waiting for a message onto its own
// scheduler's ready queue, and wake the thread that owns it. Called
// from whichever thread did the send, which is why the scheduler needs
// a lock at all.

void sched_promote(query *task)
{
	thread *owner = task->thread_ptr ? task->thread_ptr : task->pl->main_thread;
	scheduler *s = owner->sched;

	if (!s)
		return;

	sched_lock(s);

	if ((task->sched_where != SCHED_READY) && (task->sched_where != SCHED_HELD)) {
		sched_unlink(s, task);
		task->tmo_msecs = 0;
		sched_ready_push(s, task);
	}

	sched_unlock(s);
	sched_wake(owner);
}

// Where a task goes after it has had its turn. A task that errored is
// put straight back on the ready queue so it gets reaped next pass,
// rather than sitting out whatever it asked to wait for.

static void sched_park(scheduler *s, query *task, uint64_t now)
{
	if (!task->error) {
		uint64_t due;

		// A task that waits with a time limit of its own set wakes when it is due, to take the timeout.

		if ((task->waiting_io || task->tmo_msecs) && task_alarm_due(task, &due)
			&& (!task->tmo_msecs || (due < task->tmo_msecs)))
			task->tmo_msecs = due;

		if (task->waiting_io) {
			task->sched_where = SCHED_IO;
			task->sched_next = s->io_head;
			task->sched_prev = NULL;

			if (s->io_head)
				s->io_head->sched_prev = task;

			s->io_head = task;
			return;
		}

		if ((task->tmo_msecs >= now) && heap_push(s, task))
			return;
	}

	sched_ready_push(s, task);
}

static void sched_expire_timers(scheduler *s, uint64_t now)
{
	while (s->timers_used && (s->timers[0]->tmo_msecs < now)) {
		query *task = s->timers[0];
		heap_remove(s, 0);
		sched_ready_push(s, task);
	}
}

// Look at the descriptors tasks are parked on, promoting whatever woke
// or ran out of backstop. With `block` set - nothing else is runnable -
// this sleeps until one of them comes up or until the nearest deadline,
// whichever is sooner, the cap only bounding how long an interrupt can
// go unnoticed. Without it this is a check that returns immediately.
// A nonzero `until` is one more deadline: a root's receive giving up.

static void sched_wait(query *q, scheduler *s, uint64_t now, bool block, uint64_t until)
{
	unsigned n = 0;
	sched_lock(s);
	uint64_t deadline = s->timers_used ? s->timers[0]->tmo_msecs + 1 : 0;

	if (s->mtimers_used && (!deadline || ((s->mtimers[0]->due_us / 1000) + 1 < deadline)))
		deadline = (s->mtimers[0]->due_us / 1000) + 1;		// in ms, as the rest: the ms after it is due

	if (until && (!deadline || (until < deadline)))
		deadline = until;

#if USE_POLL
	// Slot 0 is always the wake pipe, so any sleep below can be ended by
	// another thread that has just promoted one of our tasks.

	unsigned wake_slot = (unsigned)-1;

	if (s->wake_fd[0] >= 0) {
		if (!s->pfds_size) {
			struct pollfd *pfds = TPL_realloc(s->pfds, 8 * sizeof(struct pollfd));
			query **owners = pfds ? TPL_realloc(s->pfd_owners, 8 * sizeof(query*)) : NULL;

			if (owners) {
				s->pfds = pfds;
				s->pfd_owners = owners;
				s->pfds_size = 8;
			} else if (pfds)
				s->pfds = pfds;
		}

		if (s->pfds_size) {
			wake_slot = n;
			s->pfds[n].fd = s->wake_fd[0];
			s->pfds[n].events = POLLIN;
			s->pfds[n].revents = 0;
			s->pfd_owners[n] = NULL;
			n++;
		}
	}

	for (query *task = s->io_head; task; task = task->sched_next) {
		if (n == s->pfds_size) {
			unsigned size = s->pfds_size ? s->pfds_size * 2 : 8;
			struct pollfd *pfds = TPL_realloc(s->pfds, size * sizeof(struct pollfd));
			query **owners = pfds ? TPL_realloc(s->pfd_owners, size * sizeof(query*)) : NULL;

			if (!owners) {
				if (pfds) s->pfds = pfds;
				break;
			}

			s->pfds = pfds;
			s->pfd_owners = owners;
			s->pfds_size = size;
		}

		s->pfds[n].fd = task->wait_fd;
		s->pfds[n].events = task->wait_events;
		s->pfds[n].revents = 0;
		s->pfd_owners[n] = task;
		n++;

		if (task->tmo_msecs && (!deadline || (task->tmo_msecs + 1 < deadline)))
			deadline = task->tmo_msecs + 1;
	}
#endif

	sched_unlock(s);

	// Clamp before narrowing: a long enough sleep/1 would otherwise
	// overflow the int and could turn into poll()'s "block forever".

	uint64_t delta = deadline && (deadline > now) ? deadline - now : 0;
	int tmo = delta > SCHED_MAX_SLEEP_MS ? SCHED_MAX_SLEEP_MS : (int)delta;

	if (!deadline)
		tmo = SCHED_MAX_SLEEP_MS;

	// A pending call_with_time_limit/2 is a deadline too. Without this
	// the sleep would run past it and the timeout would fire late by
	// however much of the cap was left.

	unsigned alarm_ms = 0;

	if (next_alarm_delay(q, &alarm_ms) && ((int)alarm_ms < tmo))
		tmo = (int)alarm_ms;

	if (!block)
		tmo = 0;

	if (!n) {
		if (block)
			msleep(tmo > 0 ? tmo : 1);

		return;
	}

#if USE_POLL
	int ready = poll(s->pfds, n, tmo);
	now = monotonic_time_in_usec() / 1000;
	sched_lock(s);

	// Drain the wake pipe if that is what ended the sleep. It carries no
	// information beyond "look again", so the bytes are discarded.

	if ((wake_slot != (unsigned)-1) && (ready > 0) && s->pfds[wake_slot].revents) {
		char buf[64];

		while (read(s->wake_fd[0], buf, sizeof(buf)) > 0)
			;

		s->wake_pending = false;
	}

	// Promote by owner rather than by walking the io list in lockstep
	// with the descriptors. The lock was released across poll(), so
	// another thread may have promoted one of these already - a lockstep
	// walk assumes the list is exactly as it was when the set was built,
	// and would put the wrong task on the wrong descriptor if it is not.
	// sched_where says whether an entry is still parked on io at all.

	for (unsigned i = 0; i < n; i++) {
		query *task = s->pfd_owners[i];

		if (!task)					// the wake pipe owns no task
			continue;

		bool woken = (ready > 0) && s->pfds[i].revents;

		if (!woken && task->tmo_msecs && (task->tmo_msecs >= now))
			continue;

		if (task->sched_where != SCHED_IO)
			continue;

		sched_unlink(s, task);
		sched_ready_push(s, task);
		task->io_ready = woken;
	}

	sched_unlock(s);
#endif
}

// A task that ends while its own tasks run is kept until they end; destroying them with it skipped their cleanups and death notices.

static void keep_for_tasks(query *task)
{
	unregister_task(task);					// first: a send or cancel now misses, as for an ended task, so no other thread reads it
#if USE_THREADS
	if (task->locks_held)
		release_task_locks(task);			// a mutex it took must not wait on its children
#endif
	task->kept_for_tasks = true;
}

#if TPL_FEATURE_NODES
// A sandbox's actor's timers end with it, so what they hold isn't kept past the limit it held them to: its timers to a
// Pid, and the tasks of its timers to a name or another node, which a cancel ends before they send.

static void drop_sandbox_timers(scheduler *s, query *task)
{
	for (query *t = task->tasks; t; t = t->next) {
		if (t->is_timer && !t->cancel_requested) {
			t->cancel_requested = true;
			sched_promote(t);
		}
	}

	if (!task->set_timers)
		return;

	msg_timer *dropped = NULL;
	unsigned n = 0;
	sched_lock(s);

	for (unsigned i = 0; i < s->mtimers_used; i++) {
		msg_timer *mt = s->mtimers[i];

		if (mt->setter == task->task_id) {
			sl_del(s->mtimer_seqs, (const void*)(uintptr_t)(mt->ref & TASK_ID_SEQ_MASK));
			mt->next = dropped;
			dropped = mt;
		} else {
			s->mtimers[n] = mt;
			mt->heap_idx = n++;
		}
	}

	s->mtimers_used = n;

	for (unsigned i = n / 2; i-- > 0;)
		mheap_down(s, i);

	sched_unlock(s);

	while (dropped) {
		msg_timer *next = dropped->next;
		free_msg_timer(dropped);
		dropped = next;
	}
}
#endif

// The last task of a kept one takes it too, and so on up while each is kept with nothing left.

static void reap_task(query *task)
{
	while (task) {
		query *parent = task->parent;
		pop_task(parent, task);
		query_destroy(task);

		if (!parent || !parent->kept_for_tasks || parent->tasks)
			break;

		task = parent;
	}
}

// A task's call_with_time_limit/2 timers are on its thread for its turn and kept with it between turns, so a
// limit is raised in the task that set it. Engines and subqueries it runs see them, as they share its thread.

static void swap_alarms(thread *t, query *task)
{
	alarm_entry *alarms = t->alarms, *by = t->timedout_by;
	int timedout = t->timedout;
	t->alarms = task->alarms;
	t->timedout_by = task->timedout_by;
	t->timedout = task->timedout;
	task->alarms = alarms;
	task->timedout_by = by;
	task->timedout = timedout;
}

// One turn of the scheduler: run a ready task, or with none sleep until
// one may be, by `until` at the latest if nonzero. sched_run() and a
// root's task_recv/2 share it. False when nothing is left to wake us.

static bool sched_step(query *q, scheduler *s, uint64_t until)
{
	uint64_t now_us = monotonic_time_in_usec(), now = now_us / 1000;
	bool posted = false;
	sched_lock(s);
	sched_expire_timers(s, now);

	if (s->mtimers_used && (s->mtimers[0]->due_us <= now_us)) {
		msg_timer *due = take_due_timers(s, now_us);
		sched_unlock(s);
		post_due_timers(q, due);			// unlocked: it takes the targets' locks
		posted = true;
		sched_lock(s);
	}

	query *task = sched_ready_pop(s);
	bool idle = !task && !s->timers_used && !s->mtimers_used && !s->io_head;

	// A yield goes straight back on the ready queue, so a task that
	// yields in a loop would keep this queue occupied and we would
	// never reach the blocking wait below - leaving anyone parked on
	// a descriptor unheard. Look at them anyway, without blocking,
	// and at most once a millisecond so this stays off the hot path.

	bool peek_io = task && s->io_head && (now > s->last_poll);

	if (peek_io)
		s->last_poll = now;

	sched_unlock(s);

	if (!task) {
		if (posted)
			return true;			// a root may have mail now: let it look before we sleep

		if (idle)
			return false;			// nothing left to wake us

		sched_wait(q, s, now, true, until);
		return true;
	}

	if (peek_io)
		sched_wait(q, s, now, false, 0);

	task->tmo_msecs = 0;
	task->waiting_io = false;

	// Where task_cancel/1's request takes effect, but for a running task's
	// '$task_cancel_signal': single-threaded here, relative to this task, so
	// arming its trap is safe in a way writing the task's flags directly from
	// whatever foreign thread called task_cancel/1 would not be.
	// The trap throws unwind(abort), an actor's kill, at its next goal, so its cleanups run, as abort/0's do.

	if (task->cancel_requested && !task->cancel_taken)
		task->cancel_taken = task->cancel_due = task->goal_trap = true;

	// A goal that succeeded leaves its choices' cleanups to run first, as a thread's do in SWI. They may yield.

	if ((!task->yielded || !task->st.instr || task->error)
		&& (task->error || !arm_leftover_cleanups(task))) {
		raise_cleanup_ball(task);
		ws_query_end(task);					// a WebSocket read or write it was parked in, abandoned

#if TPL_FEATURE_NODES
		if (task->sandbox)
			drop_sandbox_timers(s, task);
#endif

		if (task->tasks)
			keep_for_tasks(task);
		else
			reap_task(task);

		return true;
	}

	unsigned slice = __atomic_load_n(&q->pl->task_time_slice, __ATOMIC_RELAXED);		// set_prolog_flag/2 may run on another thread

	if (slice)
		do_yield_at(task, slice);

	// Deliberately outside the lock: this runs arbitrary Prolog and
	// can re-enter the scheduler.

	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;
	swap_alarms(self, task);
	start(task);
	swap_alarms(self, task);

	sched_lock(s);
	sched_park(s, task, now);
	sched_unlock(s);
	return true;
}

// Run until the caller's own subtree is done. There used to be a second
// mode that stopped as soon as one task "signalled" - yielded without
// asking for a deadline - which is how await/0 heard about send/1. All
// three went together, so what is left is the drain.
//
// False if a thread_cancel/1 or a thread_signal/2 cut it short, as they do a root's task_recv/2.

static bool sched_run(query *q)
{
	scheduler *s = sched_get(q);

	while (q->num_subtasks && !q->end_wait) {
		CHECK_INTERRUPT();

		if (cancel_pending(q) || alert_pending(q))
			return false;

		if (!sched_step(q, s, 0))
			break;
	}

	q->end_wait = false;
	return true;
}

// A task counts against everyone above it, not just its spawner, so
// that a task_wait/0 high up knows there is still work underneath it even
// when its own direct children have all finished.

static void count_subtask(query *q, int delta)
{
	for (; q; q = q->parent)
		q->num_subtasks += delta;
}

static bool push_task(query *q, query *task, bool held)
{
	scheduler *s = sched_get(q);

	if (!s)
		return false;

	task->next = q->tasks;

	if (q->tasks)
		q->tasks->prev = task;

	q->tasks = task;
	count_subtask(q, 1);
	sched_lock(s);

	if (held)
		task->sched_where = SCHED_HELD;
	else
		sched_ready_push(s, task);

	sched_unlock(s);
	return true;
}

static void pop_task(query *q, query *task)
{
	if (task->prev)
		task->prev->next = task->next;

	if (task->next)
		task->next->prev = task->prev;

	if (task == q->tasks)
		q->tasks = task->next;

	count_subtask(q, -1);
}

// Take a query's tasks off the shared queues before it is torn down.
// With a scheduler of its own this was free - the whole thing was
// freed with the query - but the queues outlive any one query now, so
// anything still sitting in them has to be unlinked or it dangles.

void sched_release(query *q)
{
	scheduler *s = sched_get(q);

	if (!s)
		return;

	sched_lock(s);

	for (query *task = q->tasks; task; task = task->next)
		sched_unlink(s, task);

	sched_unlock(s);
}

// Registry for addressing an arbitrary task by id, from any thread.
//
// One skiplist per *thread*, not per prolog instance. A task is created
// by its owning thread, destroyed by its owning thread, and - in every
// workload that spawns tasks in bulk - addressed by its owning thread,
// so all three take a lock nobody else wants. What they used to take
// was prolog_lock(), one process-wide mutex, three times per task:
// samples/skynet.pl spends its whole run creating, sending to and
// destroying 1.11M tasks, and four threads doing that could not go
// faster than one.
//
// An id carries its owner, which is what makes the per-thread split
// work at all: without it a sender holding nothing but an integer would
// have to search every thread. The layout is
//
//     id = (owning thread's chan << TASK_ID_SEQ_BITS) | seq
//
// with seq counting up per thread. chan is not reused until it wraps,
// so an id whose thread has since been retired resolves to a struct
// that no longer holds that seq - a lookup miss, existence_error, the
// same answer the global registry gave. The seq keys are small, which
// also retires the note this code used to carry about a process-wide
// uint64_t qid truncating when a skiplist key is a 32-bit uintptr_t.
//
// The bits: 24 for chan, 40 for seq, with seqs capped at TASK_SEQ_LIMIT
// (2^32 - 1 where uintptr_t is 32 bits). Timer refs draw on the same
// seqs, and a thread setting timers flat out uses up 2^40 in days and
// 2^32 in an hour. Past the limit seqs start again at 1, skipping any a
// live task or timer still holds, so a live id never names two things;
// an id dead that long may come to name a new one, as an Erlang pid can.
// chan wraps the same way, under 2^23 (take_thread_id() in bif_threads.c).

// The next seq, under t->tasks_guard on t's own thread (the only one that takes seqs or adds timers); 0 if all are held.

static uint64_t take_task_seq(thread *t)
{
	for (uint64_t tries = 0; tries < TASK_SEQ_LIMIT; tries++) {
		if (t->next_task_seq >= TASK_SEQ_LIMIT) {
			t->next_task_seq = 0;
			t->task_seq_wrapped = true;
		}

		uint64_t seq = ++t->next_task_seq;

		if (!t->task_seq_wrapped)
			return seq;

		const void *key = (const void*)(uintptr_t)seq, *v = NULL;

		if (t->tasks && sl_get(t->tasks, key, &v))
			continue;

		scheduler *s = t->sched;			// tasks_guard then the scheduler's lock, the order lock_task() callers take
		bool held = false;

		if (s) {
			sched_lock(s);
			held = s->mtimer_seqs && sl_get(s->mtimer_seqs, key, &v);
			sched_unlock(s);
		}

		if (!held)
			return seq;
	}

	return 0;
}

bool register_task(query *q)
{
	thread *t = get_self_query(q);
	acquire_lock(&t->tasks_guard);

	if (!t->tasks)
		t->tasks = sl_create(NULL, NULL, NULL);

	bool ok = false;

	if (t->tasks) {
		uint64_t seq = take_task_seq(t);
		ok = seq && sl_set(t->tasks, (const void*)(uintptr_t)seq, q);

		if (ok) {
			q->task_id = ((uint64_t)t->chan << TASK_ID_SEQ_BITS) | seq;
			q->task_owner = t;
		}
	}

	release_lock(&t->tasks_guard);
	return ok;
}

// Deliberately keyed off task_owner rather than get_self_query(): a
// query is torn down by the thread that owns it today, but nothing in
// the type system says so, and removing an entry from a registry other
// than the one it went into would leave a dangling pointer behind.

void unregister_task(query *q)
{
	// Nothing to delete unless this query ever registered itself, and
	// most never do - query_destroy() calls this for every transient
	// sub-query (findall, format's ~@, goal expansion) as well.

	if (!q->is_registered)
		return;

	thread *t = q->task_owner;

	if (!t)
		return;

	acquire_lock(&t->tasks_guard);

	if (t->tasks)
		sl_del(t->tasks, (const void*)(uintptr_t)(q->task_id & TASK_ID_SEQ_MASK));

	release_lock(&t->tasks_guard);
	q->is_registered = false;
}

// Which thread's registry an id belongs in. The common case answers
// itself: a task addressing a task of its own thread reads its own
// chan back out of the id and never touches anything shared. Only a
// genuine cross-thread send pays find_thread_by_id()'s prolog_lock().
//
// This only names the registry; callers look the id up in it and use
// what they find under one hold of that thread's tasks_guard. There is
// deliberately no "find the task for me" helper to call instead:
// returning a task pointer with the lock dropped is the exact bug class
// fixed on the thread side, since the owning thread can destroy the
// task in the window between.

thread *find_task_owner(query *q, uint64_t task_id)
{
	int chan = (int)(task_id >> TASK_ID_SEQ_BITS);
	thread *self = get_self_query(q);

	if (chan == self->chan)
		return self;

	return find_thread_by_id(q->pl, chan);
}

// Called from threads_destroy(), beside sched_destroy(), and from
// retire_thread() - a retired struct's ids stop meaning anything the
// moment it goes on the free list, and its registry has to stop
// answering for them before the struct is handed out under a new chan.

void tasks_destroy(thread *t)
{
	acquire_lock(&t->tasks_guard);

	if (t->tasks) {
		sl_destroy(t->tasks);
		t->tasks = NULL;
	}

	release_lock(&t->tasks_guard);
}

static bool bif_task_end_wait_0(query *q)
{
	if (q->parent)
		q->parent->end_wait = true;

	return true;
}

static bool bif_task_wait_0(query *q)
{
	// A cancel ends the thread, so a task that waits for its own leaves it to the query that runs it.

	if (sched_get(q) && !sched_run(q))
		return q->is_task && cancel_pending(q) ? do_yield_now(q) : throw_timeout(q);

	q->end_wait = false;
	return true;
}

static bool bif_task_yield_0(query *q)
{
	if (q->retry)
		return true;

	return do_yield_now(q);
}

static bool bif_task_call_n(query *q)
{
	GET_FIRST_ARG(p1,callable);
	const uint32_t ret_mid = q->st.mid;	// M:Goal switches below for the task; the caller stays in its own

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = p1 + 1;
		cm = deref(q, cm, p1_ctx);

		if (!is_atom(cm) && !is_var(cm))
			return throw_error(q, cm, p1_ctx, "type_error", "callable");

		if (!is_var(cm)) {
			module *m = find_module_of(q->pl, cm);
			if (m) enter_named_module(q, m, cm);
		}

		p1 += 2;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	uint32_t arity = get_arity(p1), args = 1, xarity = get_arity(q->st.instr);
	CHECKED(init_tmp_heap(q));
	CHECKED(append_to_tmp(q, p1, p1_ctx));

	while (args++ < xarity) {
		GET_NEXT_ARG(p2,any);
		CHECKED(append_to_tmp(q, p2, p2_ctx));
		arity++;
	}

	cell *tmp2 = get_tmp_heap(q, 0);
	tmp2->num_cells = tmp_heap_used(q);

	if (is_cstring(tmp2))	// a tmp copy holds no reference to the text, so there's none to take or give back
		CHECKED(convert_to_literal(q->st.m, tmp2));

	set_arity(tmp2, arity);

	tmp2->match = NULL;
	bool status;

	if (!call_check(q, tmp2, &status, true))
		return status;

	// A task is a query of its own, so the goal has to reach it as a
	// term rather than as references into our frames - a context is a
	// frame index, and means nothing over there. So: clone the assembled
	// goal, which resolves what we have bound; then rebase it into a
	// numbering of its own, which is also what turns the references
	// prepare_call() just made back into plain variables.
	//
	// The clone has to read from somewhere other than the heap it writes
	// to, hence staging the goal first. And it has to happen once, over
	// the whole goal: clone_term_to_tmp() starts a new generation on each
	// call, so cloning argument by argument renumbers each in isolation
	// and lets unrelated variables collide.

	pl_idx num_cells = tmp2->num_cells;
	cell *staged = TPL_malloc(num_cells * sizeof(cell));
	CHECKED(staged);
	copy_cells(staged, tmp2, num_cells);

	if (!init_tmp_heap(q)) {
		TPL_free(staged);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	cell *goal = clone_goal_to_tmp(q, staged, q->st.cur_ctx);
	TPL_free(staged);
	CHECKED(goal);

	cell *tmp = prepare_call(q, CALL_SKIP, goal, q->st.cur_ctx, 0);
	CHECKED(tmp);
	unsigned num_vars = rebase_term(q, tmp, 0, false);
	query *task = num_vars != UINT_MAX ? query_create_task_rebased(q, tmp, num_vars) : NULL;
	enter_module_by_id(q, ret_mid);
	CHECKED(task);
	task->yielded = task->spawned = true;
	CHECKED(push_task(q, task, false));
	return true;
}

// For library(actors/webnodes): the node's name, an interned atom set once, and whether any actor has been spawned.
// Process-wide, as task ids are. A build without nodes has no name.

#if TPL_FEATURE_NODES
static pl_idx s_node_name = ERR_IDX;
static pl_idx node_name(void) { return __atomic_load_n(&s_node_name, __ATOMIC_ACQUIRE); }
#else
static pl_idx node_name(void) { return ERR_IDX; }
#endif

static bool s_actors_spawned;

static void note_actor_spawned(void)
{
	if (!__atomic_load_n(&s_actors_spawned, __ATOMIC_RELAXED))		// no store per spawn to bounce between threads
		__atomic_store_n(&s_actors_spawned, true, __ATOMIC_RELAXED);
}

// A local actor's Pid as users see it: the integer, in *tmp, or Id@Name on the heap once the node has a name;
// NULL if out of memory.

static cell *make_actor_pid(query *q, cell *tmp, pl_int id)
{
	pl_idx name = node_name();

	if (name == ERR_IDX) {
		make_int(tmp, id);
		return tmp;
	}

	cell *c = alloc_heap(q, 3);

	if (!c)
		return NULL;

	make_struct(c, g_at_s, 2, 2);
	make_int(c+1, id);
	make_atom(c+2, name);
	return c;
}

// task_call/N with the new task's address handed back immediately,
// mirroring thread_create/2 - unlike task_self/1's lazy registration,
// this registers eagerly, before the task has run a single instruction,
// because the whole point is a caller holding Qid and being able to
// task_send/2 to it right away. No variadic task_call(Goal,A1,...,Qid) form:
// Qid is always the second and only other argument, and a caller
// wanting extra goal arguments just builds the compound itself, e.g.
// task_create(worker(A,B,C), Qid).
//
// Held, it starts with signals held, as in sig_atomic/1, until its goal calls '$sig_unblock'(0):
// an actor enters its catch/3 first, so a cancel before its first goal still reaches the recovery.
// An actor is also made on no queue, so it can't run, and end, before '$task_release' puts it there.

static bool do_task_create(query *q, bool held, bool actor, bool timer)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,var);
	cell *p3 = actor ? get_next_arg(q) : NULL;
	pl_ctx p3_ctx = q->latest_ctx;

	if (p3 && !is_var(p3))
		return throw_error(q, p3, p3_ctx, "type_error", "var");

	const uint32_t ret_mid = q->st.mid;	// M:Goal switches below for the task; the caller stays in its own

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = p1 + 1;
		cm = deref(q, cm, p1_ctx);

		if (!is_atom(cm) && !is_var(cm))
			return throw_error(q, cm, p1_ctx, "type_error", "callable");

		if (!is_var(cm)) {
			module *m = find_module_of(q->pl, cm);
			if (m) enter_named_module(q, m, cm);
		}

		p1 += 2;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	CHECKED(init_tmp_heap(q));
	CHECKED(append_to_tmp(q, p1, p1_ctx));

	uint32_t arity = get_arity(p1);
	cell *tmp2 = get_tmp_heap(q, 0);
	tmp2->num_cells = tmp_heap_used(q);

	if (is_cstring(tmp2))	// a tmp copy holds no reference to the text, so there's none to take or give back
		CHECKED(convert_to_literal(q->st.m, tmp2));

	set_arity(tmp2, arity);

	tmp2->match = NULL;
	bool status;

	if (!call_check(q, tmp2, &status, true))
		return status;

	// See bif_task_call_n just above for why this stages through a
	// malloc'd copy rather than cloning tmp2 directly.

	pl_idx num_cells = tmp2->num_cells;
	cell *staged = TPL_malloc(num_cells * sizeof(cell));
	CHECKED(staged);
	copy_cells(staged, tmp2, num_cells);

	if (!init_tmp_heap(q)) {
		TPL_free(staged);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	cell *goal = clone_goal_to_tmp(q, staged, q->st.cur_ctx);
	TPL_free(staged);
	CHECKED(goal);

	cell *tmp = prepare_call(q, CALL_SKIP, goal, q->st.cur_ctx, 0);
	CHECKED(tmp);
	unsigned num_vars = rebase_term(q, tmp, 0, false);
	query *task = num_vars != UINT_MAX ? query_create_task_rebased(q, tmp, num_vars) : NULL;
	enter_module_by_id(q, ret_mid);
	CHECKED(task);
	task->yielded = task->spawned = true;
	if (held) task->sig_block = task->block_held = 1;
	task->actor_task = actor;
	task->is_timer = timer;
	CHECKED(push_task(q, task, actor));

	if (!register_task(task))
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	task->is_registered = true;
	cell tmp_qid;
	make_int(&tmp_qid, (pl_int)task->task_id);

	if (!unify(q, p2, p2_ctx, &tmp_qid, q->st.cur_ctx))
		return false;

	if (!actor)
		return true;

	note_actor_spawned();
	cell tmp_pid, *pid = make_actor_pid(q, &tmp_pid, (pl_int)task->task_id);
	CHECKED(pid);
	return unify(q, p3, p3_ctx, pid, q->st.cur_ctx);
}

static bool bif_task_create_2(query *q)
{
	return do_task_create(q, false, false, false);
}

// task_create/2 for a timer's task, which ends with a sandbox's actor that set it (drop_sandbox_timers()).

static bool bif_sys_task_create_timer_2(query *q)
{
	return do_task_create(q, false, false, true);
}

// Held, made to wait for '$task_release', and marked as a library(actors) task actor for '$task_actor'/1, which
// spares the library a fact per actor. '$task_create_actor'(Goal, Id, Pid) gives the task id and the Pid as users
// see it, refusing a bound one first.

static bool bif_sys_task_create_actor_3(query *q)
{
	return do_task_create(q, true, true, false);
}

static bool bif_sys_set_actors_spawned_0(query *q)
{
	note_actor_spawned();
	return true;
}

static bool bif_sys_actors_spawned_0(query *q)
{
	return __atomic_load_n(&s_actors_spawned, __ATOMIC_RELAXED);
}

// Unbound, the node's name or fail; bound, set it once, true again for the same name and false for another. Without
// nodes it fails.

#if TPL_FEATURE_NODES
static bool bif_sys_node_name_1(query *q)
{
	GET_FIRST_ARG(p1,atom_or_var);
	pl_idx name = node_name();

	if (is_var(p1)) {
		if (name == ERR_IDX)
			return false;

		cell tmp;
		make_atom(&tmp, name);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	pl_idx want = intern_text(q->pl, p1);
	CHECKED(want != ERR_IDX);

	if (name == ERR_IDX)
		__atomic_compare_exchange_n(&s_node_name, &name, want, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);

	return node_name() == want;
}
#else
static bool bif_sys_node_name_1(query *q)
{
	(void)q;
	return false;
}
#endif

// A Pid as users see it: a local task id is Id@Name once the node has a name, and anything else is unchanged.
// Without nodes a Pid is its id, so '$actor_pid'/2 is =/2.

#if TPL_FEATURE_NODES
static bool bif_sys_actor_pid_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (!is_smallint(p1))
		return unify(q, p2, p2_ctx, p1, p1_ctx);

	cell tmp, *pid = make_actor_pid(q, &tmp, get_smallint(p1));
	CHECKED(pid);
	return unify(q, p2, p2_ctx, pid, q->st.cur_ctx);
}
#endif

// A task id or a timer's ref as given: 0, which names neither, for an integer that can't be one.

static uint64_t get_task_id(const cell *c)
{
	return is_int_in(c, 0, PL_INT_MAX) ? (uint64_t)get_smallint(c) : 0;
}

// The task with this id, on any thread, with its owner's tasks_guard held; NULL, and no lock held, if there is none.

static query *lock_task(query *q, uint64_t task_id, thread **owner)
{
	thread *t = find_task_owner(q, task_id);

	if (!t)
		return NULL;

	acquire_lock(&t->tasks_guard);
	const void *v = NULL;

	if (!t->tasks || !sl_get(t->tasks, (const void*)(uintptr_t)(task_id & TASK_ID_SEQ_MASK), &v)) {
		release_lock(&t->tasks_guard);
		return NULL;
	}

	*owner = t;
	return (query*)v;
}

// Let a task '$task_create_actor' made run, once actor_spawn/3 has its link, name or monitor in.

static bool bif_sys_task_release_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	thread *owner;
	query *task = lock_task(q, get_task_id(p1), &owner);

	if (!task)
		return true;

	scheduler *s = owner->sched;
	bool held = false;

	if (s) {
		sched_lock(s);
		held = task->sched_where == SCHED_HELD;
		if (held) sched_ready_push(s, task);
		sched_unlock(s);
	}

	release_lock(&owner->tasks_guard);

	if (held)
		sched_wake(owner);

	return true;
}

// The sandbox whose rules this task's acts follow: none once its death path has begun, as sandbox_bars() lets that
// through, and none in a build without nodes.

static unsigned acting_sandbox(const query *q)
{
#if TPL_FEATURE_NODES
	return q->actor_down ? 0 : q->sandbox;
#else
	(void)q;
	return 0;
#endif
}

// A sandboxed actor may send to, exit or kill only actors of its own sandbox: a tag set by '$task_sandbox'/1 and
// passed on to all a task makes. Its death path is library code telling linked and watching actors of any sandbox,
// so from '$task_actor_down' on it isn't checked. A target not found is left to the caller's existence error.

static bool sandbox_bars(query *q, uint64_t task_id)
{
	if (!acting_sandbox(q))
		return false;

	thread *owner = find_task_owner(q, task_id);

	if (!owner)
		return false;

	acquire_lock(&owner->tasks_guard);
	const void *v = NULL;
	bool found = owner->tasks
		&& sl_get(owner->tasks, (const void*)(uintptr_t)(task_id & TASK_ID_SEQ_MASK), &v);
	unsigned tag = found ? ((query*)v)->sandbox : 0;
	release_lock(&owner->tasks_guard);
	return found && (tag != q->sandbox);
}

#if TPL_FEATURE_NODES
// '$task_sandbox'(?Tag): this task's sandbox, 0 for none, or given one, puts this task in it. A task in a sandbox
// stays there: it can't leave it or join another.

static bool bif_sys_task_sandbox_1(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);

	if (is_var(p1)) {
		cell tmp;
		make_int(&tmp, q->sandbox);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	if (!is_smallint(p1) || (get_smallint(p1) < 1) || (get_smallint(p1) > UINT_MAX))
		return throw_error(q, p1, p1_ctx, "domain_error", "sandbox");

	unsigned tag = (unsigned)get_smallint(p1);

	if (q->sandbox == tag)
		return true;

	if (q->sandbox)
		return throw_error(q, p1, p1_ctx, "permission_error", "modify,sandbox");

	thread *owner = q->is_registered ? q->task_owner : NULL;		// another thread's send reads it under this lock
	if (owner) acquire_lock(&owner->tasks_guard);
	q->sandbox = tag;
	if (owner) release_lock(&owner->tasks_guard);
	return true;
}

// '$task_limits'(+Budget, +Memory): a sandboxed task's inferences for each message it takes and the memory it may
// hold, in bytes, 0 for no limit, set once, as library(actors/webnodes) starts a sandbox's actor. All it makes take
// them. Past either, the actor is ended, as the engine's goal trap says.

static bool bif_sys_task_limits_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);

	if (!q->sandbox || q->budget)
		return throw_error(q, p1, p1_ctx, "permission_error", "modify,limits");

	if (!is_smallint(p1) || (get_smallint(p1) < 1))
		return throw_error(q, p1, p1_ctx, "domain_error", "budget");

	if (!is_smallint(p2) || (get_smallint(p2) < 0))
		return throw_error(q, p2, p2_ctx, "domain_error", "memory");

	q->budget = (uint64_t)get_smallint(p1);
	q->budget_at = q->total_goals + q->budget;

	if (get_smallint(p2)) {
		q->stack_limit = (uint64_t)get_smallint(p2);
		q->account = alloc_account_open(q->stack_limit);
		q->owns_account = q->account != 0;
		alloc_account_enter(q->account);
	}

	q->goal_trap = goal_trap_armed(q);
	return true;
}

// '$task_accounts': a sandbox's memory counts what its actors allocate, strings and bigints too; not on 32-bit.

static bool bif_sys_task_accounts_0(query *q)
{
	(void)q;
	return alloc_accounts_kept();
}
#endif

// '$task_death_path': the actor's own catcher has caught what ends it, so a sandbox's limit, past, throws no more and
// its death path runs. As the handler's first goal it marks the catcher, which sets this as it takes the ball, before
// the handler's call is a goal the engine could throw at (begins_death_path() in bif_control.c).

static bool bif_sys_task_death_path_0(query *q)
{
	q->death_path = true;
	return true;
}

// '$task_limit_out'(-Why): the reason a sandbox's actor ends, once it has passed a limit: inference_limit_exceeded,
// or resource_error(stack) for its memory. Fails before.

static bool bif_sys_task_limit_out_1(query *q)
{
#if TPL_FEATURE_NODES
	GET_FIRST_ARG(p1,var);

	if (!q->limit_out)
		return false;

	if (q->limit_out == LIMIT_BUDGET) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "inference_limit_exceeded"));
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	cell *c = alloc_heap(q, 2);
	CHECKED(c);
	make_struct(c, new_atom(q->pl, "resource_error"), 1, 1);
	make_atom(c+1, new_atom(q->pl, "stack"));
	return unify(q, p1, p1_ctx, c, q->st.cur_ctx);
#else
	(void)q;
	return false;
#endif
}

// '$task_sandboxed'(-Tag): acting_sandbox(), or fail for none, as always without nodes.

#if TPL_FEATURE_NODES
static bool bif_sys_task_sandboxed_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	unsigned tag = acting_sandbox(q);

	if (!tag)
		return false;

	cell tmp;
	make_int(&tmp, tag);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}
#else
static bool bif_sys_task_sandboxed_1(query *q)
{
	(void)q;
	return false;
}
#endif

// '$actor_spawn_route'(+Opts, -Route): how actor_spawn/3 makes an actor, found in one call, as a branch for each case
// in Prolog cost a spawn more than the rest of the choice: sandboxed in a sandbox (as '$task_sandboxed'/1 succeeds),
// options for options naming node/1 or thread/1 or holding a variable, else task. The atoms are looked up once.
// Without nodes there is no sandbox, and any options go the options way, which finds thread(true) or makes a task.

static pl_idx s_route_task = ERR_IDX, s_route_options = ERR_IDX;
#if TPL_FEATURE_NODES
static pl_idx s_route_sandboxed = ERR_IDX, s_route_node = ERR_IDX, s_route_thread = ERR_IDX;
#endif

static pl_idx route_atom(query *q, pl_idx *cache, const char *name)
{
	pl_idx a = __atomic_load_n(cache, __ATOMIC_RELAXED);

	if (a == ERR_IDX) {
		a = new_atom(q->pl, name);
		__atomic_store_n(cache, a, __ATOMIC_RELAXED);
	}

	return a;
}

static bool bif_sys_actor_spawn_route_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil);
	GET_NEXT_ARG(p2,var);
	pl_idx *cache = &s_route_task;
	const char *name = "task";

#if !TPL_FEATURE_NODES
	if (!is_nil(p1)) {
		cache = &s_route_options;
		name = "options";
	}
#else
	if (acting_sandbox(q)) {
		cache = &s_route_sandboxed;
		name = "sandboxed";
	} else {
		pl_idx node = route_atom(q, &s_route_node, "node"), thread = route_atom(q, &s_route_thread, "thread");
		PROLOG_LIST_HANDLER(p1);

		while (is_iso_list(p1)) {
			cell *h = PROLOG_LIST_HEAD(p1);
			h = deref(q, h, p1_ctx);

			if (is_var(h) || (is_compound(h) && (get_arity(h) == 1) && (is_named(h, node) || is_named(h, thread)))) {
				cache = &s_route_options;
				name = "options";
				break;
			}

			p1 = PROLOG_LIST_TAIL(p1);
			p1 = deref(q, p1, p1_ctx);
			p1_ctx = q->latest_ctx;
		}
	}
#endif

	cell tmp;
	make_atom(&tmp, route_atom(q, cache, name));
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// '$task_may_reach'(+Pid): Pid is an actor this task may send to, exit or kill, as sandbox_bars() says; else
// permission_error(access, actor, Pid). For actor_exit/2, whose kill of a thread actor goes by thread_cancel/1.
// Without nodes any is.

#if TPL_FEATURE_NODES
static bool bif_sys_task_may_reach_1(query *q)
{
	GET_FIRST_ARG(p1,integer);

	if (sandbox_bars(q, get_task_id(p1)))
		return throw_error(q, p1, p1_ctx, "permission_error", "access,actor");

	return true;
}
#else
static bool bif_sys_task_may_reach_1(query *q)
{
	(void)q;
	return true;
}
#endif

// Whether a task id, on any thread, names a task not yet '$task_actor_down', on a thread that hasn't finished (one not
// yet joined still has its tasks). Both go under the owner's tasks_guard, so a link asserted before a live answer is
// seen by the notices sent after going down.

static bool bif_sys_task_alive_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	thread *owner;
	query *task = lock_task(q, get_task_id(p1), &owner);

	if (!task)
		return false;

	bool alive = !task->actor_down && !owner->is_finished;
	release_lock(&owner->tasks_guard);
	return alive;
}

// Whether a task id names a task actor ('$task_create_actor') that is alive as '$task_alive' means it.

static bool bif_sys_task_actor_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	thread *owner;
	query *task = lock_task(q, get_task_id(p1), &owner);

	if (!task)
		return false;

	bool ok = task->actor_task && !task->actor_down;
	release_lock(&owner->tasks_guard);
	return ok;
}

// Notes, before library(actors) asserts a fact naming a task, that its death path has facts to look for. As
// with '$task_alive', a mark made before a live answer is seen by '$task_actor_down'/1; one made after
// it is for a fact the asserter itself takes back. A task that has ended needs none.

static bool bif_sys_task_actor_facts_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	thread *owner;
	query *task = lock_task(q, get_task_id(p1), &owner);

	if (task) {
		task->actor_facts = true;
		release_lock(&owner->tasks_guard);
	}

	return true;
}

// How many messages wait for a task, read under the locks a send takes; for library(actors)' actor_property/2.

static bool bif_sys_task_mailbox_size_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,any);
	thread *owner;
	query *target = lock_task(q, get_task_id(p1), &owner);

	if (!target)
		return false;

	scheduler *s = sched_get(target);
	if (s) sched_lock(s);
	pl_int n = (pl_int)list_count(&target->mailbox);
	if (s) sched_unlock(s);
	release_lock(&owner->tasks_guard);
	cell tmp;
	make_int(&tmp, n);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_sys_task_actor_down_0(query *q)
{
	thread *owner = q->is_registered ? q->task_owner : NULL;

	if (!owner)
		return true;

	acquire_lock(&owner->tasks_guard);
	q->actor_down = true;
	release_lock(&owner->tasks_guard);
	return true;
}

// '$task_actor_down', unifying Noted with whether '$task_actor_facts'/1 marked this task first; true
// for a query that is not registered, which cannot be told.

static bool bif_sys_task_actor_down_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	thread *owner = q->is_registered ? q->task_owner : NULL;
	bool noted = true;

	if (owner) {
		acquire_lock(&owner->tasks_guard);
		q->actor_down = true;
		noted = q->actor_facts;
		release_lock(&owner->tasks_guard);
	}

	cell tmp;
	make_atom(&tmp, noted ? g_true_s : g_false_s);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// The hidden variable an instruction sets afresh: a choice index, or $member/3's place in its list

static const cell *opened_var(const cell *c)
{
	if (!is_interned(c) || !get_arity(c))
		return NULL;

	unsigned a = get_arity(c);
	const cell *v = c + 1;

	if (is_named(c, g_sys_member_s) && (a == 3))
		v += v->num_cells, v += v->num_cells;
	else if (!((is_named(c, g_sys_succeed_on_retry_s) && (a == 4))
		|| (is_named(c, g_sys_fail_on_retry_s) && (a == 3))
		|| (is_named(c, g_sys_catch_s) && (a == 5))))
		return NULL;

	return is_var(v) ? v : NULL;
}

// One that reads a choice index back, from such a variable or given outright

static bool is_closer(const cell *c)
{
	if (!is_interned(c) || (get_arity(c) != 1) || (!is_var(c+1) && !is_integer(c+1)))
		return false;

	return (c->val_off == g_sys_cut_s) || (c->val_off == g_sys_drop_barrier_s)
		|| (c->val_off == g_sys_block_catcher_s) || (c->val_off == g_sys_catch_exit_s);
}

typedef struct { pl_ctx ctx; unsigned num; bool opened; } fork_var;

// The task runs the rest of the clause as its compiled cells, so a $jump's offset still lands. Its variables are
// renumbered into the task's frame, and a prologue of =/2 goals binds them to copies of their values here.

static query *fork_task(query *q, cell *start, pl_idx code_cells, fork_var *vars, unsigned *idx)
{
	unsigned n = 0, nb = 0;

	for (pl_idx i = 0; i < code_cells; i++) {
		const cell *c = start + i;

		if (!is_var(c))
			continue;

		pl_ctx ctx = is_ref(c) ? c->val_ctx : q->st.cur_ctx;
		unsigned k = 0;

		while ((k < n) && ((vars[k].ctx != ctx) || (vars[k].num != c->var_num)))
			k++;

		if (k == n)
			vars[n++] = (fork_var){ctx, c->var_num, false};

		idx[i] = k;
	}

	// A construct opened after the fork runs whole in the task: its hidden variable starts unbound there.

	for (const cell *c = start; c < (start + code_cells); c += c->num_cells) {
		const cell *v = opened_var(c);

		if (v)
			vars[idx[v - start]].opened = true;
	}

	unsigned num_vars = n;
	cell *vals = NULL, *cycles = NULL;

	for (unsigned k = 0; k < n; k++) {
		if (vars[k].opened)
			continue;

		cell r;
		make_ref(&r, vars[k].num, vars[k].ctx);

		if (!(nb++ ? append_list(q, &r) : allocate_list(q, &r)))
			return NULL;
	}

	pl_idx size = code_cells;

	if (nb) {
		cell *l = end_list(q);
		if (!l || !init_tmp_heap(q)) return NULL;
		cell *clone = clone_whole_to_tmp(q, l, q->st.cur_ctx);
		if (!clone) return NULL;
		vals = prepare_call(q, CALL_SKIP, clone, q->st.cur_ctx, 0);
		if (!vals) return NULL;
		num_vars = rebase_term(q, vals, n, false);
		if (num_vars == UINT_MAX) return NULL;

		if (is_image(vals)) {						// the list, with a goal to join its values' cycles first
			cycles = vals;
			size += cycles->num_cells;
			vals += 2;
		}

		for (const cell *v = vals; !is_nil(v); v = v + 1 + v[1].num_cells)
			size += 2 + v[1].num_cells;
	}

	cell *blk = TPL_malloc(sizeof(cell) * (size + 1)), *dst = blk;
	if (!blk) return NULL;
	const cell *v = vals;

	if (cycles) {
		dst += copy_cells(dst, cycles, cycles->num_cells);
		image_to_goal(blk);
	}

	for (unsigned k = 0; k < n; k++) {
		if (vars[k].opened)
			continue;

		const cell *h = v + 1;
		make_instr(dst, g_unify_s, bif_iso_unify_2, 2, 1 + h->num_cells);
		dst++;
		make_var(dst, g_anon_s, k);
		dst->flags &= ~FLAG_VAR_ANON;					// it occurs again, in the code
		dst++;
		dst += copy_cells(dst, h, h->num_cells);
		v = h + h->num_cells;
	}

	cell *code = dst;
	dst += copy_cells(dst, start, code_cells);

	for (pl_idx i = 0; i < code_cells; i++) {
		cell *c = code + i;

		if (!is_var(c))
			continue;

		c->var_num = idx[i];
		c->flags &= ~FLAG_VAR_REF;
	}

	// One whose opener ran before the fork reads a choice the task doesn't have: the task is outside that construct.

	for (cell *c = code; c < dst; c += c->num_cells) {
		if (is_closer(c) && (!is_var(c+1) || !vars[c[1].var_num].opened)) {
			make_instr(c, g_true_s, bif_iso_true_0, 0, 0);
			make_instr(c+1, g_true_s, bif_iso_true_0, 0, 0);
		}
	}

	if (dst == blk)
		make_instr(dst++, g_true_s, bif_iso_true_0, 0, 0);	// nothing after the fork: a body of END alone isn't callable

	query *task = query_create_task_code(q, blk, dst - blk, num_vars);
	TPL_free(blk);
	return task;
}

static bool bif_task_fork_0(query *q)
{
	cell *start = q->st.instr + q->st.instr->num_cells, *end = start;

	while (!is_end(end))
		end += end->num_cells;

	// In a goal a builtin built at run time, which returns from its end, the goal stops where the builtin's own instructions start.

	if (end->ret_instr) {
		for (cell *c = start; c < end; c += c->num_cells) {
			if (is_builtin(c) && c->bif_ptr && (c->bif_ptr->name[0] == '$')) {
				end = c;
				break;
			}
		}
	}

	pl_idx code_cells = end - start;
	fork_var *vars = TPL_malloc(sizeof(fork_var) * (code_cells + 1));
	unsigned *idx = TPL_malloc(sizeof(unsigned) * (code_cells + 1));
	query *task = vars && idx ? fork_task(q, start, code_cells, vars, idx) : NULL;
	TPL_free(idx);
	TPL_free(vars);
	CHECKED(task);
	task->yielded = true;
	CHECKED(push_task(q, task, false));
	return false;
}

static bool bif_sys_cancel_future_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	uint64_t future = get_smalluint(p1);

	for (query *task = q->tasks; task; task = task->next) {
		if (task->future == future) {
			task->cancel_requested = true;

			// Take it off whatever it was waiting for, so the cancel
			// lands on the next pass rather than whenever its
			// descriptor or deadline happens to come up.

			scheduler *s = sched_get(q);

			if (s && (task->sched_where != SCHED_READY)) {
				sched_lock(s);

				if (task->sched_where != SCHED_READY) {
					sched_unlink(s, task);
					sched_ready_push(s, task);
				}

				sched_unlock(s);
			}

			break;
		}
	}

	return true;
}

static bool bif_sys_set_future_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	q->future = get_smalluint(p1);
	return true;
}

// '$task_cancel_signal': sent by a task_cancel/1 on another thread, run by whatever this thread runs at its next goal
// outside sig_block. If that is the cancelled task, its cancel is armed here, on its own thread, as its scheduler
// would: a task that never yields doesn't go back to its scheduler.

static bool bif_sys_task_cancel_signal_0(query *q)
{
	if (q->is_task && q->cancel_requested && !q->cancel_taken)
		q->cancel_taken = q->cancel_due = q->goal_trap = true;

	return true;
}

// Cross-thread task cancellation, addressed by qid instead of the
// future-id $cancel_future/1 uses (and restricted to the caller's own
// children, via q->tasks - a qid found through the registry can belong
// to any thread). Only cancel_requested gets written here; see its
// comment in internal.h and the check in sched_run() for why the
// trap that actually stops the task has to be armed on the
// task's own owning thread, not this one. sched_promote() is the same
// unconditionally-safe call task_send/2 already makes - a no-op if the task
// is already ready or running, which just means the cancellation is
// picked up next time it parks. A task on another thread may be running
// and never park, so that thread is sent '$task_cancel_signal' too.

static bool bif_task_cancel_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	uint64_t task_id = get_task_id(p1);

	if (sandbox_bars(q, task_id))
		return throw_error(q, p1, p1_ctx, "permission_error", "access,actor");

	thread *owner = find_task_owner(q, task_id);

	if (!owner)
		return throw_error(q, p1, p1_ctx, "existence_error", "task");

	// Lookup and use under one hold of the owner's lock: the owning
	// thread destroys its own tasks, so a pointer resolved and then
	// used with the lock dropped in between can be freed underneath.

	acquire_lock(&owner->tasks_guard);
	const void *v = NULL;
	bool found = owner->tasks
		&& sl_get(owner->tasks, (const void*)(uintptr_t)(task_id & TASK_ID_SEQ_MASK), &v);
	query *target = found ? (query*)v : NULL;

	if (!target || !target->is_task) {
		release_lock(&owner->tasks_guard);
		return throw_error(q, p1, p1_ctx, "existence_error", "task");
	}

	target->cancel_requested = true;
	sched_promote(target);
	release_lock(&owner->tasks_guard);

#if USE_THREADS
	if (owner != get_self_query(q)) {
		cell tmp;
		make_instr(&tmp, new_atom(q->pl, "$task_cancel_signal"), bif_sys_task_cancel_signal_0, 0, 0);
		CHECKED(send_thread_signal(owner, &tmp));
	}
#endif

	return true;
}

// A task's own mailbox. Minimal on purpose - no from_chan-shaped extra
// baggage beyond what a reply-to address needs (from_qid), unlike
// thread.c's msg, which this deliberately does not share: the two
// mailboxes are locked differently (a task's under its owning thread's
// scheduler->guard, not a thread's own guard) and qid does not fit
// where from_chan does (uint64_t vs int).

// A task destroyed with unread mail still owns those cells' references -
// query_destroy() calls this before it starts unsharing the heap, same
// as thread teardown draining its own queue.

void drain_mailbox(query *q)
{
	task_msg *m;

	while ((m = list_pop_front(&q->mailbox)))
		free_msg(m);

	TPL_free(q->call_refs);
	q->call_refs = NULL;
	q->call_refs_n = q->call_refs_cap = 0;
}

static bool bif_task_self_1(query *q)
{
	GET_FIRST_ARG(p1,var);

	// Registered lazily, here, rather than at query construction: the
	// only way anyone else ever learns this qid is by this query telling
	// them (there's no other way to enumerate qids), so a query that
	// never calls task_self/1 is unreachable and not worth a registry
	// slot. This covers a plain top-level directive's query exactly the
	// same as a task's or a thread's - none of them are otherwise
	// distinguishable from the countless transient queries (format's
	// ~@, with_output_to, goal/term expansion) that come and go by the
	// thousand and must never touch the registry.

	if (!q->is_registered) {
		CHECKED(register_task(q));
		q->is_registered = true;
	}

	cell tmp;
	make_int(&tmp, (pl_int)q->task_id);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// A copy of the term for a mailbox, owning its references; NULL when memory runs out.

static task_msg *make_msg(query *q, cell *p, pl_ctx p_ctx, uint64_t from_qid)
{
	if (!init_tmp_heap(q))
		return NULL;

	cell *c = clone_whole_to_tmp(q, p, p_ctx);

	if (!c)
		return NULL;

	// The tmp heap holds no references (see alloc_tmp()): dup_cells() takes the message's own, which its reader drops.

	task_msg *m = TPL_malloc(sizeof(task_msg) + (sizeof(cell)*c->num_cells));

	if (!m)
		return NULL;

	m->from_qid = from_qid;
	dup_cells(m->c, c, c->num_cells);

	// The message outlives the mapping any slice in it points into.
	// Unsliced here, not in the tmp heap: this copy owns the reference the
	// new string carries, and a slice had none for dup_cells() to share.

	if (!unslice_cells(m->c, m->c->num_cells)) {
		unshare_cells(m->c, m->c->num_cells);
		TPL_free(m);
		return NULL;
	}

	return m;
}

// A Pid as Id@Node, as a node's Pids are.

static bool is_at_pid(const cell *c)
{
	return is_compound(c) && is_named(c, g_at_s) && (get_arity(c) == 2);
}

// The N of a ref '$ref'(Me, N) the task q made, else -1. Me is q's id, the Id of an Id@Node its caller unwrapped.

static pl_int own_ref_seq(const query *q, const cell *me, const cell *n)
{
	if (!is_smallint(me) || ((uint64_t)get_smallint(me) != q->task_id) || !is_smallint(n) || (get_smallint(n) < 0))
		return -1;

	return get_smallint(n);
}

static bool is_ref_term(const cell *c)
{
	return is_compound(c) && is_named(c, g_sys_ref_s) && (get_arity(c) == 2);
}

// A reply to a call of target's that is over, timed out or answered: dropped, as Erlang drops one sent to an alias
// its call has deactivated. Under the owner's tasks_guard.

static bool is_stale_reply(const query *target, const cell *c)
{
	if (!is_compound(c) || !is_named(c, g_sys_reply_s) || (get_arity(c) != 2) || !is_ref_term(c + 1))
		return false;

	const cell *me = c + 2, *seq = me + me->num_cells;		// a message is flat, its ref's arguments in line
	const pl_int n = own_ref_seq(target, is_at_pid(me) ? me + 1 : me, seq);

	if (n < 0)
		return false;

	for (unsigned i = 0; i < target->call_refs_n; i++) {
		if (target->call_refs[i] == n)
			return false;
	}

	return true;
}

// '$task_call_ref'(Ref, Open): actor_call/4 awaits a reply to Ref while open, so post_msg() lets it in.

static bool bif_sys_task_call_ref_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom);
	thread *t = q->task_owner;				// the registry post_msg() finds q in, as unregister_task()'s

	if (!is_ref_term(p1) || !t)
		return true;

	cell *a1 = p1 + 1, *a2 = a1 + a1->num_cells;
	const cell *me = deref(q, a1, p1_ctx);
	pl_ctx me_ctx = q->latest_ctx;

	if (is_at_pid(me))
		me = deref(q, (cell*)me + 1, me_ctx);

	const cell *seq = deref(q, a2, p1_ctx);
	const pl_int n = own_ref_seq(q, me, seq);

	if (n < 0)
		return true;

	bool ok = true;
	acquire_lock(&t->tasks_guard);

	if (is_named(p2, g_true_s)) {
		if (q->call_refs_n == q->call_refs_cap) {
			unsigned cap = q->call_refs_cap ? q->call_refs_cap * 2 : 4;
			pl_int *refs = TPL_realloc(q->call_refs, sizeof(pl_int) * cap);

			if (refs) {
				q->call_refs = refs;
				q->call_refs_cap = cap;
			} else
				ok = false;
		}

		if (ok)
			q->call_refs[q->call_refs_n++] = n;
	} else {
		for (unsigned i = 0; i < q->call_refs_n; i++) {
			if (q->call_refs[i] == n) {
				q->call_refs[i] = q->call_refs[--q->call_refs_n];
				break;
			}
		}
	}

	release_lock(&t->tasks_guard);
	return ok ? true : throw_error(q, p1, p1_ctx, "resource_error", "memory");
}

// Put m in the mailbox of owner's task task_id, resolved and delivered
// under one hold of the owner's lock: dropping it in between is what let a
// target be destroyed by its own thread between being found and being
// written to. False if the task has gone, and m is still the caller's.

static bool post_msg(thread *owner, uint64_t task_id, task_msg *m)
{
	acquire_lock(&owner->tasks_guard);
	const void *v = NULL;
	bool found = owner->tasks
		&& sl_get(owner->tasks, (const void*)(uintptr_t)(task_id & TASK_ID_SEQ_MASK), &v);
	query *target = found ? (query*)v : NULL;

	if (!target) {
		release_lock(&owner->tasks_guard);
		return false;
	}

	if (is_stale_reply(target, m->c)) {
		release_lock(&owner->tasks_guard);
		free_msg(m);
		return true;
	}

	scheduler *s = sched_get(target);

	if (s) sched_lock(s);
	m->seq = ++target->mailbox_seq;
	list_push_back(&target->mailbox, m);
	if (s) sched_unlock(s);

	// Safe unconditionally, not just when target happens to be parked:
	// sched_where reads SCHED_READY both while genuinely on the ready
	// queue and while actively running (sched_ready_pop() does not
	// change it, only sched_park() does, after start() returns), and
	// promoting either case is a correct no-op. No separate waiter
	// list needed - unlike a thread's mailbox, which several tasks
	// could be parked on at once, a task's own mailbox has at most one
	// possible waiter: itself.

	sched_promote(target);
	release_lock(&owner->tasks_guard);
	return true;
}

static bool do_task_send(query *q, bool checked)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,nonvar);
	uint64_t task_id = get_task_id(p1);

	if (checked && sandbox_bars(q, task_id))
		return throw_error(q, p1, p1_ctx, "permission_error", "access,actor");

	thread *owner = find_task_owner(q, task_id);

	if (!owner)
		return throw_error(q, p1, p1_ctx, "existence_error", "task");

	// A sender that never called task_self/1 gets its id now, so the receiver's from(Pid) names something it can answer.

	if (!q->is_registered) {
		CHECKED(register_task(q));
		q->is_registered = true;
	}

	// Built before the lock, not under it: cloning the term and
	// allocating the message are the expensive half of a send, and the
	// owner's registry is exactly what a busy thread's own tasks are
	// contending for.

	task_msg *m = make_msg(q, p2, p2_ctx, q->task_id);

	if (!m)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	if (!post_msg(owner, task_id, m)) {
		free_msg(m);
		return throw_error(q, p1, p1_ctx, "existence_error", "task");
	}

	return true;
}

static bool bif_task_send_2(query *q)
{
	return do_task_send(q, true);
}

// '$task_send_named'(+Id, +Msg): task_send/2 without the sandbox's check by Pid, for library(actors) once its own
// check has let a send by name through: a sandbox may send to the names on its list, whose holders aren't in it.
// Without nodes it is task_send/2 (g_tasks_bifs).

#if TPL_FEATURE_NODES
static bool bif_sys_task_send_named_2(query *q)
{
	return do_task_send(q, false);
}
#endif

// actor_send_after/4 to a Pid: Us microseconds from now on the monotonic
// clock, kept on this thread's scheduler. The ref comes from the thread's
// task ids, so it is never reused and names no task, and is the message's
// sender, as the timer task's own id was.

static bool bif_sys_task_send_after_4(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,nonvar);
	GET_NEXT_ARG(p4,var);
	uint64_t us = (uint64_t)clamp_int(p1, 0, PL_INT_MAX / 2), now = monotonic_time_in_usec();

	if (is_smallint(p2) && sandbox_bars(q, (uint64_t)get_smallint(p2)))
		return throw_error(q, p2, p2_ctx, "permission_error", "access,actor");

	scheduler *s = sched_get(q);
	thread *t = get_self_query(q);

	if (!s)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	acquire_lock(&t->tasks_guard);
	uint64_t seq = take_task_seq(t);
	release_lock(&t->tasks_guard);

	if (!seq)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	uint64_t ref = ((uint64_t)t->chan << TASK_ID_SEQ_BITS) | seq;
	msg_timer *mt = TPL_malloc(sizeof(msg_timer));
	task_msg *m = mt ? make_msg(q, p3, p3_ctx, ref) : NULL;

	if (!m) {
		TPL_free(mt);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	mt->due_us = now + us;
	mt->ref = ref;
	mt->target = is_smallint(p2) ? (uint64_t)get_smallint(p2) : 0;	// a bigint names no task: dropped when due, as a send is
	mt->next = NULL;
	mt->m = m;
#if TPL_FEATURE_NODES
	mt->sandbox = q->sandbox;
	mt->setter = q->sandbox ? q->task_id : 0;
	q->set_timers = q->set_timers || q->sandbox;
#endif
	sched_lock(s);

	if (!s->mtimer_seqs)
		s->mtimer_seqs = sl_create(NULL, NULL, NULL);

	bool ok = s->mtimer_seqs && sl_set(s->mtimer_seqs, (const void*)(uintptr_t)seq, mt);

	if (ok && !mheap_push(s, mt)) {
		sl_del(s->mtimer_seqs, (const void*)(uintptr_t)seq);
		ok = false;
	}

	sched_unlock(s);

	if (!ok) {
		free_msg_timer(mt);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	cell tmp;
	make_int(&tmp, (pl_int)ref);
	return unify(q, p4, p4_ctx, &tmp, q->st.cur_ctx);
}

// A sandboxed task cancels only its own sandbox's timers.

static bool may_cancel_timer(const query *q, const msg_timer *mt)
{
#if TPL_FEATURE_NODES
	return !q->sandbox || (mt->sandbox == q->sandbox);
#else
	(void)q;
	(void)mt;
	return true;
#endif
}

// Stop a timer of '$task_send_after'/4 from any thread. Fails if it has
// fired or been cancelled, or the ref is not one, or is another sandbox's;
// one that succeeds stops the message, as firing takes it off the heap
// under the same lock.

static bool bif_sys_task_cancel_timer_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	uint64_t ref = get_task_id(p1);
	thread *owner = find_task_owner(q, ref);
	scheduler *s = owner ? owner->sched : NULL;

	if (!s)
		return false;

	sched_lock(s);
	const void *v = NULL;
	msg_timer *mt = s->mtimer_seqs
		&& sl_get(s->mtimer_seqs, (const void*)(uintptr_t)(ref & TASK_ID_SEQ_MASK), &v)
		? (msg_timer*)v : NULL;

	if (mt && (mt->ref == ref) && may_cancel_timer(q, mt)) {
		mheap_remove(s, mt->heap_idx);
		sl_del(s->mtimer_seqs, (const void*)(uintptr_t)(ref & TASK_ID_SEQ_MASK));
	} else
		mt = NULL;

	sched_unlock(s);

	if (!mt)
		return false;

	free_msg_timer(mt);
	return true;
}

// Taking a message renews a sandbox's budget, so a long-lived actor is bounded for each request (docs/web-actors.md,
// decision 2). Not once it has run out: that ends the actor.

static void renew_budget(query *q)
{
#if TPL_FEATURE_NODES
	if (q->budget && !q->limit_out)
		q->budget_at = q->total_goals + q->budget;
#else
	(void)q;
#endif
}

// The hooks a receive's match woke accepted it: take the message, so the receive goes on after it, and drop the
// receive's choice, which their once/1 left on top, else leave it to fail. Only this task takes from its mailbox.

static bool bif_sys_task_take_message_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	const uint64_t seq = (uint64_t)get_smallint(p1);
	const pl_idx cp = (pl_idx)get_smallint(p2);
	scheduler *s = sched_get(q);
	if (s) sched_lock(s);
	task_msg *m;

	for (m = list_front(&q->mailbox); m && (m->seq != seq); m = list_next(m))
		;

	if (m)
		list_remove(&q->mailbox, m);

	if (s) sched_unlock(s);

	if (!m)
		return false;

	unshare_cells(m->c, m->c->num_cells);
	TPL_free(m);
	renew_budget(q);

	if (q->st.cp == (cp + 1))
		drop_choice(q);
	else
		GET_CHOICE(cp)->fail_on_retry = true;

	return true;
}

// A hook a receive's match woke may refuse it, as in SWI's thread_get_message/2: the message stays, for
// '$task_take_message'/2 once the hooks accept it, and the receive's choice is kept for a refusal to go on.

static bool defer_task_take(query *q, const task_msg *m)
{
	cell goal[3];
	make_instr(goal, new_atom(q->pl, "$task_take_message"), bif_sys_task_take_message_2, 2, 2);
	make_uint(goal+1, m->seq);
	make_uint(goal+2, q->st.cp - 1);
	return do_post_unify_hook_once_then(q, goal);
}

static bool bif_task_recv_1(query *q)
{
	GET_FIRST_ARG(p1,any);

	// Under our own scheduler's lock: another thread's task_send/2 can be
	// pushing into this mailbox concurrently right now.

	scheduler *s = sched_get(q);
	if (s) sched_lock(s);

	task_msg *m = list_front(&q->mailbox);
	const frame *f = GET_CURR_FRAME();
	const uint64_t seen = q->retry ? (uint64_t)q->st.cnt : 0;

	while (m && (m->seq <= seen))
		m = list_next(m);

	while (m) {
		q->st.cnt = (int64_t)m->seq;
		CHECKED(push_choice(q), if (s) sched_unlock(s));
		cell *tmp = import_term_to_heap(q, m->c, q->st.cur_ctx);
		CHECKED(tmp, if (s) sched_unlock(s));

		const bool ok = unify(q, p1, p1_ctx, tmp, q->st.cur_ctx);

		if (q->did_throw || q->walk_oom) {				// an error, so the message stays
			if (s) sched_unlock(s);
			return false;
		}

		if (ok) {
			q->cur_task_qid = m->from_qid;

			if (q->run_hook) {
				if (s) sched_unlock(s);
				return defer_task_take(q, m);
			}

			list_remove(&q->mailbox, m);
			if (s) sched_unlock(s);
			unshare_cells(m->c, m->c->num_cells);
			TPL_free(m);
			renew_budget(q);
			drop_choice(q);
			return true;
		}

		retry_choice(q);
		m = list_next(m);
	}

	if (s) sched_unlock(s);
	return false;
}

// Backstop nap for task_recv/2's park, mirroring MSG_TASK_POLL_MS
// (bif_threads.c): task_send/2 already promotes this task on every send
// (sched_promote() is a correct no-op if we are not actually parked
// yet, per its own comment), so this is not the wakeup path in the
// ordinary case - it only bounds how long a missed promote (this task
// not yet parked at the moment a concurrent send() calls it) costs.
// A root's receive polls at this rate only where there is no wake pipe.

#define TASK_RECV_POLL_MS 5

// Blocking counterpart to task_recv/1, with the same in-place selective
// scan. Opts takes timeout(Seconds) (int or float); with no timeout,
// blocks indefinitely. See do_match_message_()'s do_wait_message() in
// bif_threads.c for the dual-path pattern this mirrors, and why it has
// to be dual: do_yield() only parks a *task* (it is a correct no-op -
// an immediate `true` - for anything else, per its own q->is_task
// guard), but task_recv/2 can just as well be called from a plain top-level
// directive or a thread's own root query, which are not tasks. Get
// this wrong and a non-task caller's do_yield() silently no-ops,
// making the surrounding task_recv/2 vacuously "succeed" without binding or
// checking anything at all - caught by a test where a message that was
// never sent appeared to have been received instantly.
//
// So: q->is_task parks via do_yield() and returns to the scheduler,
// same as task_recv/1's plain wait would if it had one; otherwise this
// loops in C, running the thread's tasks between scans, as task_wait/0
// does, since one of them may be what answers; with none ready it sleeps
// on the wake pipe that task_send/2's sched_promote() writes to. It used
// to nap 5 ms at a time, so its own tasks never ran and a reply from
// another thread took up to a nap to be seen. The deadline lives in
// q->st.uv2, not a local, as for do_match_message_(): a parked task and a
// match a hook refused retry from the top, and q->retry - true on that
// re-entry - stops it being recomputed there.

// Whether a message matches task_recv/2's first argument and, with any(Patterns), the first pattern to unify with it,
// and with from(F) whether F unifies with its sender. Bindings are left for the caller's choice to keep or undo; -1 is out of
// memory, and q->did_throw is set if matching raised an error.

static int match_task_msg(query *q, cell *p1, pl_ctx p1_ctx, cell *any, pl_ctx any_ctx, cell *from, pl_ctx from_ctx, cell *msg, uint64_t from_qid, bool actor)
{
	if (!unify(q, p1, p1_ctx, msg, q->st.cur_ctx) || q->did_throw)
		return q->walk_oom ? -1 : 0;

	if (from) {
		cell *f = deref(q, from, from_ctx);			// again: matching the message may have bound it
		pl_ctx f_ctx = q->latest_ctx;
		cell tmp, *sender = &tmp;

		if (actor && !is_integer(f))
			sender = make_actor_pid(q, &tmp, (pl_int)from_qid);
		else
			make_int(&tmp, (pl_int)from_qid);

		if (!sender)
			return -1;

		if (!unify(q, f, f_ctx, sender, q->st.cur_ctx) || q->did_throw)
			return q->walk_oom ? -1 : 0;
	}

	if (!any)
		return 1;

	PROLOG_LIST_HANDLER(any);

	while (is_iso_list(any)) {
		cell *h = PROLOG_LIST_HEAD(any);
		h = deref(q, h, any_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!push_choice(q))
			return -1;

		const bool ok = unify(q, h, h_ctx, msg, q->st.cur_ctx);

		if (q->did_throw || q->walk_oom)
			return q->walk_oom ? -1 : 0;

		if (ok) {
			drop_choice(q);
			return 1;
		}

		retry_choice(q);
		any = PROLOG_LIST_TAIL(any);
		any = deref(q, any, any_ctx);
		any_ctx = q->latest_ctx;
	}

	return 0;
}

// For '$actor_recv'/2 (actor), from(Pid) also takes Id@Node naming this node, and binds an unbound Pid as users see it.

static bool do_task_recv(query *q, bool actor)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);
	PROLOG_LIST_HANDLER(p2);
	cell *p2_orig = p2;
	pl_ctx p2_orig_ctx = p2_ctx;
	double timeout = -1.0;
	cell *any = NULL, *from = NULL;
	pl_ctx any_ctx = 0, from_ctx = 0;

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!is_interned(h) || !is_compound(h))
			return throw_error(q, h, h_ctx, "domain_error", "read_option");

		if (!CMP_STRING_TO_CSTR(q, h, "timeout")) {
			cell *c1 = deref(q, FIRST_ARG(h), h_ctx);

			if (!is_number(c1))
				return throw_error(q, c1, h_ctx, "type_error", "read_option");

			// As in SWI, zero or less doesn't wait: a negative was taken as no timeout at all
			timeout = wait_seconds(c1);

			if (timeout < 0.0)
				timeout = 0.0;
		} else if (!CMP_STRING_TO_CSTR(q, h, "any") && (get_arity(h) == 1)) {
			any = deref(q, FIRST_ARG(h), h_ctx);
			any_ctx = q->latest_ctx;
			cell *l = any;
			pl_ctx l_ctx = any_ctx;
			PROLOG_LIST_HANDLER(l);

			while (is_iso_list(l)) {
				l = PROLOG_LIST_TAIL(l);
				l = deref(q, l, l_ctx);
				l_ctx = q->latest_ctx;
			}

			if (is_var(l))
				return throw_error(q, any, any_ctx, "instantiation_error", "list");

			if (!is_nil(l))
				return throw_error(q, any, any_ctx, "type_error", "list");
		} else if (!CMP_STRING_TO_CSTR(q, h, "from") && (get_arity(h) == 1)) {
			from = deref(q, FIRST_ARG(h), h_ctx);
			from_ctx = q->latest_ctx;

			if (actor && is_compound(from) && (from->val_off == g_at_s) && (get_arity(from) == 2)) {
				cell *id = deref(q, FIRST_ARG(from), from_ctx);			// Id@Node naming this node; Id may be unbound
				cell *node = deref(q, NEXT_ARG(FIRST_ARG(from)), from_ctx);
				pl_ctx node_ctx = q->latest_ctx;
				pl_idx name = node_name();

				if (is_var(node))
					return throw_error(q, node, node_ctx, "instantiation_error", "node");

				if (name == ERR_IDX)
					return throw_error(q, node, node_ctx, "existence_error", "node");

				if (!is_atom(node) || CMP_STRING_TO_CSTR(q, node, GET_POOL(q, name)))
					return throw_error(q, from, from_ctx, "domain_error", "local_actor");

				if (!is_var(id) && !is_integer(id))
					return throw_error(q, from, from_ctx, "type_error", "integer");
			} else if (!is_var(from) && !is_integer(from))
				return throw_error(q, from, from_ctx, "type_error", "integer");
		} else
			return throw_error(q, h, h_ctx, "domain_error", "read_option");

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	if (is_var(p2))
		return throw_error(q, p2_orig, p2_orig_ctx, "instantiation_error", "get_option");

	if (!is_nil(p2))
		return throw_error(q, p2_orig, p2_orig_ctx, "type_error", "list");

	if (!q->retry) {
		pl_int tmo_ms = timeout >= 0 ? (pl_int)(timeout * 1000) : -1;
		q->st.uv2 = (tmo_ms >= 0) ? (monotonic_time_in_usec() / 1000) + tmo_ms : 0;
	}

	const uint64_t deadline = q->st.uv2;

	// The messages tried are passed over after a wait, or a match a hook refused: a parked task and that refusal
	// retry this, with q->st.cnt as its choice kept it.

	uint64_t seen = q->retry ? (uint64_t)q->st.cnt : 0;

	while (!q->halt && !q->abort) {
		scheduler *s = sched_get(q);
		if (s) sched_lock(s);

		task_msg *m = list_front(&q->mailbox);
		const frame *f = GET_CURR_FRAME();

		while (m && (m->seq <= seen))
			m = list_next(m);

		while (m) {
			seen = m->seq;
			q->st.cnt = (int64_t)seen;
			CHECKED(push_choice(q), if (s) sched_unlock(s));
			cell *tmp = import_term_to_heap(q, m->c, q->st.cur_ctx);
			CHECKED(tmp, if (s) sched_unlock(s));
			int ok = match_task_msg(q, p1, p1_ctx, any, any_ctx, from, from_ctx, tmp, m->from_qid, actor);
			CHECKED(ok >= 0, if (s) sched_unlock(s));

			if (q->did_throw) {
				if (s) sched_unlock(s);
				return false;
			}

			if (ok) {
				q->cur_task_qid = m->from_qid;

				if (q->run_hook) {
					if (s) sched_unlock(s);
					return defer_task_take(q, m);
				}

				list_remove(&q->mailbox, m);
				if (s) sched_unlock(s);
				unshare_cells(m->c, m->c->num_cells);
				TPL_free(m);
				renew_budget(q);
				drop_choice(q);
				return true;
			}

			retry_choice(q);
			m = list_next(m);
		}

		if (s) sched_unlock(s);
		q->st.cnt = (int64_t)seen;
		uint64_t now = monotonic_time_in_usec() / 1000;

		if (deadline && (now >= deadline))
			return false;

		if (q->is_task) {
			uint64_t left = deadline ? deadline - now : 0;
			uint64_t nap = TASK_RECV_POLL_MS;

			if (deadline && (nap > left))
				nap = left;

			return do_yield(q, nap < 1 ? 1 : (int)nap);
		}

		// A surrounding call_with_time_limit/2 fires only here: this loop reaches no CHECK_INTERRUPT().

		if (interrupt_pending(q) && check_interrupt(q))
			return false;

		// A thread_cancel/1 ends the thread here, and a thread_signal/2 runs, then this goal again.

		if (cancel_pending(q) || alert_pending(q))
			return throw_timeout(q);

		if (!s) {
			msleep(TASK_RECV_POLL_MS);
			continue;
		}

		uint64_t until = deadline;
#if !USE_POLL
		if (!until || (until > now + TASK_RECV_POLL_MS))
			until = now + TASK_RECV_POLL_MS;		// no wake pipe: a send from another thread is seen by polling
#endif

		if (!sched_step(q, s, until))
			sched_wait(q, s, now, true, until);
	}

	return false;
}

static bool bif_task_recv_2(query *q)
{
	return do_task_recv(q, false);
}

static bool bif_sys_actor_recv_2(query *q)
{
	return do_task_recv(q, true);
}

builtins g_tasks_bifs[] =
{
	{"task_self", 1, bif_task_self_1, "-integer", false, false, BLAH},
	{"task_send", 2, bif_task_send_2, "+integer,+term", false, false, BLAH},
#if TPL_FEATURE_NODES
	{"$task_send_named", 2, bif_sys_task_send_named_2, "+integer,+term", false, false, BLAH},
#else
	{"$task_send_named", 2, bif_task_send_2, "+integer,+term", false, false, BLAH},
#endif
	{"$task_send_after", 4, bif_sys_task_send_after_4, "+integer,+integer,+term,-integer", false, false, BLAH},
	{"$task_cancel_timer", 1, bif_sys_task_cancel_timer_1, "+integer", false, false, BLAH},
	{"task_recv", 1, bif_task_recv_1, "?term", false, false, BLAH},
	{"$task_take_message", 2, bif_sys_task_take_message_2, "+integer,+integer", false, false, BLAH},
	{"$task_call_ref", 2, bif_sys_task_call_ref_2, "+term,+atom", false, false, BLAH},
	{"task_recv", 2, bif_task_recv_2, "?term,+list", false, false, BLAH},
	{"task_create", 2, bif_task_create_2, ":callable,-integer", false, false, BLAH},
	{"$task_create_timer", 2, bif_sys_task_create_timer_2, ":callable,-integer", false, false, BLAH},
	{"task_cancel", 1, bif_task_cancel_1, "+integer", false, false, BLAH},
	{"$task_cancel_signal", 0, bif_sys_task_cancel_signal_0, NULL, false, false, BLAH},
	{"$task_release", 1, bif_sys_task_release_1, "+integer", false, false, BLAH},
	{"$task_create_actor", 3, bif_sys_task_create_actor_3, ":callable,-integer,-term", false, false, BLAH},
	{"$task_alive", 1, bif_sys_task_alive_1, "+integer", false, false, BLAH},
#if TPL_FEATURE_NODES
	{"$task_sandbox", 1, bif_sys_task_sandbox_1, "?integer", false, false, BLAH},
	{"$task_limits", 2, bif_sys_task_limits_2, "+integer,+integer", false, false, BLAH},
	{"$task_accounts", 0, bif_sys_task_accounts_0, NULL, false, false, BLAH},
#endif
	{"$task_may_reach", 1, bif_sys_task_may_reach_1, "+integer", false, false, BLAH},
	{"$task_sandboxed", 1, bif_sys_task_sandboxed_1, "-integer", false, false, BLAH},
	{"$task_limit_out", 1, bif_sys_task_limit_out_1, "-term", false, false, BLAH},
	{"$task_death_path", 0, bif_sys_task_death_path_0, NULL, false, false, BLAH},
	{"$actor_spawn_route", 2, bif_sys_actor_spawn_route_2, "+list,-atom", false, false, BLAH},
	{"$task_actor", 1, bif_sys_task_actor_1, "+integer", false, false, BLAH},
	{"$task_actor_facts", 1, bif_sys_task_actor_facts_1, "+integer", false, false, BLAH},
	{"$task_actor_down", 0, bif_sys_task_actor_down_0, NULL, false, false, BLAH},
	{"$task_actor_down", 1, bif_sys_task_actor_down_1, "-atom", false, false, BLAH},
	{"$task_mailbox_size", 2, bif_sys_task_mailbox_size_2, "+integer,?integer", false, false, BLAH},
	{"$set_actors_spawned", 0, bif_sys_set_actors_spawned_0, NULL, false, false, BLAH},
	{"$actors_spawned", 0, bif_sys_actors_spawned_0, NULL, false, false, BLAH},
	{"$node_name", 1, bif_sys_node_name_1, "?atom", false, false, BLAH},
#if TPL_FEATURE_NODES
	{"$actor_pid", 2, bif_sys_actor_pid_2, "+term,?term", false, false, BLAH},
#else
	{"$actor_pid", 2, bif_iso_unify_2, "+term,?term", false, false, BLAH},
#endif
	{"$actor_recv", 2, bif_sys_actor_recv_2, "?term,+list", false, false, BLAH},

	{"task_call", 1, bif_task_call_n, ":callable", false, false, BLAH},
	{"task_call", 2, bif_task_call_n, ":callable,?term", false, false, BLAH},
	{"task_call", 3, bif_task_call_n, ":callable,?term,?term", false, false, BLAH},
	{"task_call", 4, bif_task_call_n, ":callable,?term,?term,?term", false, false, BLAH},
	{"task_call", 5, bif_task_call_n, ":callable,?term,?term,?term,?term", false, false, BLAH},
	{"task_call", 6, bif_task_call_n, ":callable,?term,?term,?term,?term,?term", false, false, BLAH},
	{"task_call", 7, bif_task_call_n, ":callable,?term,?term,?term,?term,?term,?term", false, false, BLAH},
	{"task_call", 8, bif_task_call_n, ":callable,?term,?term,?term,?term,?term,?term,?term", false, false, BLAH},

	{"task_end_wait", 0, bif_task_end_wait_0, NULL, false, false, BLAH},
	{"task_wait", 0, bif_task_wait_0, NULL, false, false, BLAH},
	{"task_yield", 0, bif_task_yield_0, NULL, false, false, BLAH},
	{"task_fork", 0, bif_task_fork_0, NULL, false, false, BLAH},

	{"$cancel_future", 1, bif_sys_cancel_future_1, "+integer", false, false, BLAH},
	{"$set_future", 1, bif_sys_set_future_1, "+integer", false, false, BLAH},

	{0}
};
