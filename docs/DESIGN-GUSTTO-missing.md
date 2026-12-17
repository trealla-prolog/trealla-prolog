# The GUSTTO missing list: a design

**Update (2026-12-17).** `library(actors/tasks)` and
`library(actors/threads)` are removed, with their tests
(`tests/sundry/task_actors.pl`, `tests/misc/thread_actors.pl`), so paths
to them below are as they were. Their cases that still apply to
`library(actors)` are in `tests/sundry/actors.pl`, `tests/misc/actors_threads.pl`
(`link_and_monitor_race` for the link race) and `tests/sundry/actors_timers.pl`.

The Erlang comparison in `docs/DESIGN-GUSTTO.md` (2026-12-08) listed ten
things Erlang processes have that `library(actors/threads)` and
`library(actors/tasks)` lack, "roughly by value". The list now lives here,
as it was written, and this note takes each item in turn: what Trealla
already has, what SWI, Scryer and GNU do, a design, a rough size and risk,
and a recommendation. A suggested order is at the end.

**Verdict in one line:** do item 6's C half first, since it fixes three
real gaps found while probing (one of them task actors dying silently with
whoever spawned them) and lets every later item be written once instead of
twice; then 3, 1, 2 and 4 as one new library release; 5, 7, 8 and part of 9
after; defer 10 and the rest of 9 until someone needs them, as phase 4's
rule already says.

Probed 2026-12-09 on main at `9e722053` with `tpl` v4.0.23-5, against
SWI-Prolog 11.1.0, Scryer v0.10.0-434 and GNU Prolog 1.6.0. Probe files are
not in the tree; each finding below says what was run.

## The list

1. *Monitors.* `actor_monitor(Pid, Ref)` giving `down(Ref, Pid, Reason)`,
   one way, any number per pair, removable, and answered at once with
   `noproc` for a dead Pid. Links are the wrong tool for a client
   watching a server it does not own. Monitors are what a call with a
   timeout is built on.
2. *Synchronous call.* `actor_call(Pid, Request, Reply, Timeout)`: tag
   the request with a fresh ref, monitor the callee, wait for the reply
   or its death, raise on either failure. Half the plumbing exists:
   every message records its sender (`from_qid`, `bif_tasks.c`), and a
   receive copies it into `q->cur_task_qid`, which nothing reads. A
   `from(Pid)` option on `task_recv/2` would expose it, as phase 5
   deferred "until there's a concrete need".
3. *Receive on several patterns.* Erlang's `receive` takes the first
   message, in mailbox order, that matches any clause. One unification
   pattern cannot say `reply(Ref, _)` or `down(Ref, _, _)`, and taking
   messages out to test them loses their order. A list of patterns in
   `task_recv/2`'s options, matched in C, needs no nested `start()`.
4. *Exit propagation.* Here every actor in effect traps exits: a linked
   actor's crash becomes a message that may never be read, and the
   partner runs on (probed: the middle of a chain stays alive). Erlang's
   default kills linked actors on an abnormal exit unless they trap,
   which is what lets a group fail as one. That needs a trap flag per
   actor and `actor_exit(Pid, Reason)` for sending an exit with a reason
   (`kill` untrappable). Making it the default changes current
   behaviour.
5. *Names.* Thread actors take `alias(A)`; task actors refuse a non
   integer (`type_error(integer, foo)` from `task_send/2`). Supervisor
   children cannot be named on either backend, so a restarted child gets
   a new Pid nobody can find. Without names, restarts mostly do not help.
6. *One Pid space.* A thread actor that calls `task_self/1` already
   answers `task_send/2` (probed). A single library over task ids, with
   a spawn option choosing a thread or a task, would make Pids
   interchangeable, let one supervisor watch both kinds and replace two
   copies of the same 160 lines.
7. *Timers.* `send_after(Delay, Pid, Msg, TRef)` and a cancel, on the
   timer heap tasks already have, rather than a sleeping task per timer.
8. *Introspection.* Whether a Pid is alive, its mailbox length, its links
   and monitors, the live actors. `message_queue_property/2` gives a
   size for thread queues; task mailboxes have nothing.
9. *More supervision.* Restart types (transient would stop the
   restart of a child that finished normally), one_for_all and rest_for_one, children
   added while running, a list of children with current Pids, shutdown
   with a grace period, nested supervisors that report failure upward.
10. *A server behaviour.* A loop with call, cast and info handlers over a
   state, on top of 1 and 2.

## What the other systems have

Scryer and GNU have no threads at all: `thread_create/3` raises
`existence_error(procedure, thread_create/3)` in both. So for all ten items
they have nothing to compare, and the comparison is with SWI and Erlang.

SWI has threads, message queues and SWI-shaped selective receive, the
surface Trealla copied, but no actor layer: no `spawn`, `monitor` or
`receive` predicates (probed with `predicate_property/2`). It does have
`alarm/4` in `library(time)`, `prolog_listen(thread_exit, Goal)` as a hook
on any thread's end, `thread_alias/1`, and `message_queue_property/2`
working on a thread's own queue. Torbjörn Lager's Web Prolog, which runs on
Trealla through an adapter (#1179), builds monitors and a clause-and-guard
`receive/1` in Prolog over `thread_get_message/3` and a deferred queue; it
is the nearest Prolog precedent for items 1 to 5.

## Found while probing

Five things that are not on the list but shape it, and a sixth below.

- *A task actor dies, silently, when the actor that spawned it ends.* A
  task is a child of the query that created it, and `query_destroy()`
  destroys its children (`src/query.c`, the `while (q->tasks)` loop). So a
  task actor that spawns another and then finishes normally takes the
  other with it, mid-run, with no cleanup and no death path: an actor
  linked to it hears nothing, and its link stays until that actor ends
  too. Probed: the grandchild's message never came, and the linked
  watcher got no notice in either of two runs. Erlang processes are
  independent of the process that spawned them; here they are a tree. It
  has not shown up because skynet's parents wait for every child and a
  supervisor outlives its children. It is a bug in
  `library(actors/tasks)` today, and items 1, 4, 7 and 9 all assume it is
  fixed. Fixed 2026-12-09 (item 6).
- *A non-task receive polls, and starves its own tasks.* `task_recv/2`
  called from a directive or a thread's root query sleeps 5 ms at a time
  (`TASK_RECV_POLL_MS`, `bif_tasks.c`) instead of waiting on the
  scheduler's wake pipe. A ping-pong between two thread roots over
  `task_send/2` and `task_recv/2` took 6.5 ms a round trip; the same over
  `thread_get_message/2` took 0.019 ms. Worse, it does not run the caller's
  tasks while it waits: `task_actor_spawn(child(Me), _)` followed by
  `task_actor_recv(M, [timeout(1)])` from a directive times out, and
  works only with a `task_wait` in between. That is the starvation
  `library/actors/tasks.pl` documents for supervisors, but it applies to any
  root that spawns a task actor and waits for its reply. Fixed 2026-12-09
  (item 6): the round trip takes 0.008 ms, the directive gets its reply,
  and a `call_with_time_limit/2` around such a receive, which never fired,
  fires.
- *`message_queue_property/2` fails on a thread's queue.* `size(N)` works on
  a queue from `message_queue_create/2`, but fails for `main` and for a
  created thread, where SWI answers. Item 8 in the list above says it
  "gives a size for thread queues", which was not so. Fixed 2026-12-09:
  a thread or its alias answers `size(N)`, and `alias(A)` if it has one.
- *Destroying a query with many unrun tasks is quadratic.*
  `sched_release()` calls `sched_unlink()` once per child, and each walks
  the singly linked ready list. `halt` after creating N tasks that never ran
  took 0.45 s at 10k, 3.4 s at 20k and 21 s at 40k, with `sched_unlink` the
  top of every stack in a `sample` of the 40k run. It bites any parent that
  ends with a large unrun subtree, not only `halt`. Fixed 2026-12-09: both
  queues are doubly linked, and 40k takes 0.14 s.
- *A pending task costs about 21 KB.* RSS went from 11 MB to 32 MB with
  1,000 sleeping tasks and to 225 MB with 10,000. Creating one takes about
  2 µs. This is the number item 7 turns on.

Item 6's C half fixes the first two; the first is done. The other three
are separate, small, and worth doing whatever happens to the list.

One more turned up while testing that fix, unrelated to actors:
`task_fork/0`'s continuation runs only the first goal of the rest of the
clause. `( task_fork, assertz(p(1)), assertz(p(2)), fail ; true ),
task_wait` leaves `p(1)` alone, from a clause or from a task, with or
without a yield between, and bindings made before the fork are lost. It
has done that since 2022. Fixed 2026-12-09: the task
gets the rest of the clause as compiled cells, its variables renumbered
into its own frame and bound to copies of their values.

## How the pieces depend on each other

Today there are two libraries of about 200 lines each, one addressing
actors by thread id and one by task id, with their own link tables,
death paths and supervisors. Every item on the list, done as things stand,
is done twice. Item 6 removes that, but only once a thread's root query can
wait on its task mailbox as cheaply as on its thread queue (the second
finding above), and once a task actor no longer dies with its spawner (the
first). Items 1, 4, 7 and 9 all promise notices that the first finding
would lose.

Item 2 needs item 1 (a call watches its callee) and item 3 (it waits for a
reply or a death notice, two patterns). Item 4 changes what a link does,
so it has to land in the same release as the library it changes, or it
breaks that library's users later. Item 9 wants 1, 2, 4 and 5. Item 10 is a
thin loop over 1 and 2.

## The items

### 1. Monitors

**What is there.** Nothing. Links are the only death notice, and they are
two-way: a client that links to a server it does not own tells the server
about its own death too.

**Elsewhere.** SWI has no message-based monitor; `prolog_listen(thread_exit,
G)` runs a hook, and `thread_join/2` or `thread_property(T, status(S))`
read the status. Web Prolog has `monitor/2` and `demonitor/1`. In Erlang a
monitor is one-way, there can be any number per pair, each has its own
reference, and a monitor of a dead process answers at once with `noproc`.

**Design.** Prolog, in the actor library. `actor_monitor(+Pid, -Ref)` and
`actor_demonitor(+Ref)`, with `actor_demonitor(+Ref, [flush])` also taking
an already delivered `down(Ref, _, _)` out of the mailbox. The notice is
`down(Ref, Pid, Reason)`, with the same reasons as `exit/2`: `true`,
`false`, `exception(E)`, `cancelled`, `exited(T)` and `noproc`.

- A monitor is a fact `'$actor_monitor'(Target, Ref, Watcher)`. No set
  check: each call makes a new one.
- `Ref` is `'$ref'(WatcherId, Seq)`, with Seq from a counter in the
  watcher's own global variables. Globals are per task and per thread
  since `b4f25e3b`, and the watcher's id is unique, so no lock is needed
  to make a fresh ref.
- Adding one races the target's death exactly as linking does, and takes
  the same protocol `actor_link/1` already uses: assert, then check the
  target is alive; if not, whichever side retracts the fact sends the one
  notice. `link_race` in `tests/misc/thread_actors.pl` is the test to copy.
- The dying actor sends its `down` notices in the same place as its link
  notices, and drops the monitors it held on others. It checks for any
  first, as the link code does, since skipping link work for actors with
  no links is what kept skynet fast (5.7 s to 5.45 s).
- `actor_monitor/2` raises `instantiation_error` for an unbound Pid and
  `type_error(integer, Pid)` for anything else that is not a Pid or (with
  item 5) a registered name.

A plain thread root or directive can monitor, since it has an id once it
calls `task_self/1`. That is the client this item is for.

**Size and risk.** About 50 lines of Prolog and 100 of tests: a live
target's death, a dead target's `noproc`, two monitors giving two notices,
`demonitor` with and without `flush`, a watcher's death leaving no facts,
and the race. Low risk: it is the link protocol with one direction.

**Recommendation: do**, in the new library (item 6).

Done 2026-12-09 in `library(actors)`, as designed, with the monitors a
watcher holds kept in a second fact so its death drops them without a scan.

### 2. Synchronous call

**What is there.** Every task message records its sender (`from_qid`), and
a receive copies it into `q->cur_task_qid`, which nothing reads.
`task_recv(x, [from(F)])` raises `domain_error(read_option, from(_))`.

**Elsewhere.** SWI has no call; the idiom is to send `request(Me, Ref, R)`
and wait for `reply(Ref, X)` with a timeout. Erlang's `gen_server:call/3`
monitors the callee, sends `{call, {Pid, Ref}, Req}`, and waits for the
reply or the `'DOWN'`, 5 s by default.

**Design.** Prolog, over items 1 and 3:

```prolog
actor_call(Pid, Request, Reply, Timeout) :-
	actor_monitor(Pid, Ref),
	actor_self(Me),
	actor_send(Pid, '$call'('$from'(Me, Ref), Request)),
	'$call_timeout'(Timeout, Opts),
	(	actor_recv(M, [any(['$reply'(Ref, R), down(Ref, _, Why)])|Opts])
	->	actor_demonitor(Ref, [flush]),
		( M = down(_, _, _) -> '$call_failed'(Pid, Why) ; Reply = R )
	;	actor_demonitor(Ref, [flush]),
		ignore(actor_recv('$reply'(Ref, _), [timeout(0)])),
		throw(error(timeout_error(actor_call, Pid), actor_call/4))
	).

actor_reply('$from'(Pid, Ref), Reply) :- actor_send(Pid, '$reply'(Ref, Reply)).
```

The callee receives `'$call'(From, Request)` and answers with
`actor_reply(From, Reply)`. A callee that was already dead raises
`existence_error(actor, Pid)` straight away, from the `noproc` notice; one
that dies during the call raises `error(actor_error(Pid, Reason),
actor_call/4)`. `Timeout` is in seconds, as for `task_recv/2`, and
`infinite` means none, which `'$call_timeout'/2` turns into no option, since
the C option takes only a number. The reply is matched as `'$reply'(Ref,
R)` and unified with `Reply` after: a pattern with the caller's `Reply` in
it would leave a reply it does not match in the mailbox and wait out the
timeout. A reply that lands between the timeout and the demonitor is taken
out too. The error terms are a choice to make;
`timeout_error/2` is the shape a stream read already raises when it outlasts
its `timeout(_)` (`src/query.h`), as in SWI.

The reply address travels in the message, as in Erlang, because the reply
needs the ref and only the message can carry it. So a `from(Pid)` option
on `task_recv/2` is not needed for a call. It is still cheap and useful for
plain messages: about 10 lines of C binding `cur_task_qid`. A sender that
never called `task_self/1` has no id yet (`from_qid` is 0); the send should
register it then, so `from(Pid)` always names something that can be
answered.

A reply that arrives later than that stays in the caller's mailbox for
good. Erlang had the same leak until OTP 24, which fixed it with process
aliases: the reply goes to an alias that the runtime drops once the call
gives up. That would be C in `task_send/2`, a per-task set of live reply
refs. Leave it until a long-running client shows the leak.

**Size and risk.** About 40 lines of Prolog, 10 of C for `from(Pid)`, and
tests for an answered call, a callee dying mid-call, an already dead callee,
a timeout leaving no stray `down`, a nested call, and a call from a thread
root. Low risk once 1 and 3 are in.

**Recommendation: do**, after 1 and 3. Add `from(Pid)` at the same time.

`from(Pid)` done 2026-12-09, unified as part of the match, so a bound Pid
takes only that sender's messages, and a sender with no id yet is
registered by its send. `actor_call/3,4` and `actor_reply/2` done the same
day in `library(actors)`, with the proposed error terms (decided), and 5 s
when no timeout is given.

### 3. Receive on several patterns

**What is there.** `task_recv/1,2` and `thread_get_message/2,3` take one
pattern and scan the mailbox in order, leaving what does not match in
place.

**Elsewhere.** SWI's `thread_get_message/3` takes one pattern too, and
ignores options it does not know (`from(_)` passes silently). Web Prolog's
`receive/1` takes clauses with guards, done in Prolog by taking messages
out into a deferred queue, made safe against signals with `sig_atomic/1`
(#1179). Erlang tries each message in mailbox order against every clause in
turn.

**Design.** C, in `task_recv/2`: an option `any(Patterns)`. The first
message, in mailbox order, that unifies with some pattern in the list is
taken; that pattern, the first in list order to match, is unified with it,
and so is the first argument, which is usually a fresh variable used to
tell which one matched:

```prolog
task_recv(M, [any([reply(Ref, R), down(Ref, _, Why)]), timeout(5)])
```

The scan loop already imports each message to the heap once; the change is
an inner loop over the patterns, each tried between `push_choice()` and
`retry_choice()` as the single pattern is now. `any([])` never matches, so
with a timeout it is Erlang's `receive after T`. A non-list raises
`type_error(list, P)`. `task_recv/1` has no options argument and stays
single-pattern; `task_recv(M, [any(Ps), timeout(0)])` is its several-pattern
form.

Guards are left out on purpose: they would mean running Prolog inside the
scan, a nested `start()`, which this item exists to avoid. A guard can
still be written as a narrower pattern, or with Web Prolog's deferred
queue in Prolog. `thread_get_message/3` stays as it is, SWI-shaped, since
after item 6 actors do not use it.

**Size and risk.** About 50 lines of C and 60 of tests: the earliest
message wins whatever the pattern order, pattern order breaks a tie on one
message, skipped messages keep their order, a timeout, and the errors. Low
risk, but it is the receive path, so check `samples/skynet_tasks.pl` (1.11M
actors) shows no change when the option is absent.

**Recommendation: do**, early. It is small and item 2 needs it.

Done 2026-12-09, as designed, in `tests/sundry/task_recv_options.pl`.

### 4. Exit propagation

**What is there.** Every actor in effect traps exits. Probed: in a chain
where the leaf throws, the middle actor receives `exit(Leaf,
exception(boom))` and keeps running.

**Elsewhere.** SWI, Scryer and GNU have nothing like it. In Erlang a
process that does not trap exits dies when a linked process dies with any
reason but `normal`, with the same reason, so a group of linked processes
fails as one. A trapping process gets the exit as a message instead.
`exit(Pid, Reason)` sends an exit signal; `kill` cannot be trapped and is
reported as `killed`.

**Design.** Prolog, in the actor library.

- `actor_flag(trap_exit, Bool)` sets the caller's flag, as Erlang's
  `process_flag/2`. It is a fact keyed by Pid, since the dying actor reads
  its partners' flags when it sends notices.
- A dying actor with any reason but `true` cancels each linked partner that
  does not trap, and sends `exit/2` to those that do. Here `false`,
  `exception(_)`, `cancelled` and `exited(_)` are all abnormal; only a goal
  that succeeded is normal.
- The victim should die with the propagated reason, not `cancelled`.
  `task_cancel/1` takes no reason, so the reason is asserted as
  `'$actor_exit_reason'(Pid, R)` before the cancel and read by the victim's
  death path. If two propagations race, the first fact wins. The death path
  retracts the fact however the actor ended, or one asserted for an actor
  already on its way out stays behind.
- Cancelling goes through `actor_cancel/1`, not `task_cancel/1`, because
  `task_cancel/1` refuses a thread root's id (probed:
  `existence_error(task, Id)`; it accepts only `is_task` queries). After
  item 6 a thread-backed actor's Pid is its root query's task id, so the
  library needs the thread behind it: a fact `'$actor_thread'(Pid, T)`
  written at spawn, or a private C lookup from task id to thread. Then
  `thread_cancel/1` as now.
- `actor_exit(+Pid, +Reason)`: `kill` cancels with reason `killed`, even a
  trapping actor; `true` is ignored by a non-trapping actor; anything else
  cancels a non-trapping actor or reaches a trapping one as `exit(Me,
  Reason)`.
- Supervisors trap exits, as in OTP.

Cancellation is cooperative for tasks and signal-based for threads, so a
victim busy in a long C call dies when it returns. That is true of
`task_cancel/1` and `thread_cancel/1` today and needs saying, not fixing.

The hard part is the default. Making non-trapping the default changes what
every current program that links sees. The way out is item 6: a new
library has no users, so it can take Erlang's default from its first
release, while `library(actors/threads)` and `library(actors/tasks)` keep
trapping (they set the flag at spawn). That only works if this item ships
in the same release as the new library. Shipping the new library first
with trapping on, and changing it later, is the breaking change this avoids.

**Size and risk.** About 60 lines of Prolog and 100 of tests: a chain dies
as one with the leaf's reason, a trapping middle survives and gets the
message, `kill` gets through a trap as `killed`, `true` does not kill, a
normal end does not propagate, and a race test in the style of `link_race`.
Medium risk: several actors dying at once, each cancelling the others.

**Recommendation: do**, with item 6's library, as its default.

Done 2026-12-09 in `library(actors)`, non-trapping by default and with
`false` abnormal (both decided). Settled on the way: a query the library
did not spawn, such as a directive or a thread's own goal, cannot be made
to die, so it always gets the `exit/2` message; a non-trapping actor that
links to one already down gets `existence_error(actor, Pid)`, as Erlang's
`link/1` raises `noproc`; and stopping a supervisor, or its giving up, ends
the children as `shutdown` whether they trap or not, where OTP sends
`shutdown` and kills after a timeout.

### 5. Names

**What is there.** Thread actors take `alias(A)`. Task actors refuse an
atom: `task_send(foo, x)` raises `type_error(integer, foo)`, and so does
`task_actor_send(foo, x)`, which calls it. Supervisor children cannot be
named on either backend.

**Elsewhere.** SWI names threads and queues with `alias(A)`. Erlang has
`register/2`, `whereis/1` and `unregister/1`; a send to a name nobody holds
raises `badarg`.

**Design.** Prolog registry in the actor library:
`actor_register(+Name, +Pid)`, `actor_unregister(+Name)`,
`actor_whereis(+Name, -Pid)`, and a spawn option `name(N)` that registers
before the actor runs. `actor_send/2`, `actor_monitor/2`, `actor_link/1`
and `actor_call/4` take a name where they take a Pid, resolved at the
call. A name nobody holds raises `existence_error(actor, Name)`, as a send
to a missing thread alias does now. A dying actor drops its names.

- Registering a name that is held, or a Pid that already has one, raises
  `permission_error(create, actor_name, Name)`. The check and the assert
  go under the mutex links already take (`sig_atomic/1` alone where there
  are no threads), or two actors can take one name at once.
- Threads, queues and mutexes share one alias namespace on purpose (a thread
  is also a queue and a mutex). Actor names should not open a second one
  that can disagree, so registering a name that is already a thread, queue
  or mutex alias is refused the same way. A thread-backed actor does not
  also take its name as a thread alias, or `thread_send_message(N, M)` and
  `actor_send(N, M)` would reach two different mailboxes.
- A restart re-registers. A name still held by a Pid that is no longer
  alive (`'$task_alive'/1`) may be taken over, which covers a restart that
  overtakes the old actor's death path.

The lookup is a first-argument-indexed fact, about the cost of one clause
call per named send. Nothing here needs C.

**Size and risk.** About 50 lines of Prolog and 60 of tests. Low risk.

**Recommendation: do**, with item 9's named children, which is where it
pays.

Done 2026-12-09 in `library(actors)`: `actor_register/2`,
`actor_unregister/1`, `actor_whereis/2` and a `name(N)` spawn option. A name
is taken wherever a Pid is, so `actor_monitor(foo, R)` with no `foo` now
raises `existence_error(actor, foo)` where it raised a type error. Named
supervisor children come with item 9's restart types.

### 6. One Pid space

**What is there.** Two libraries and two kinds of Pid. A thread actor
that calls `task_self/1` already answers `task_send/2` (probed), so the
addressing exists. The receive does not (second finding), and a task
actor's life is bounded by its spawner's (first finding).

**Elsewhere.** Erlang has one kind of process. SWI has only threads.

**Design.** Two halves.

*C half.* Done 2026-12-09. The non-task path of `task_recv/2` no longer
sleeps in 5 ms slices. It runs the calling thread's tasks while it waits,
as `task_wait/0` does, and when none is ready it sleeps in `sched_wait()`
on the wake pipe, with the earliest of its own deadline, the timer heap's
and any `call_with_time_limit/2`'s. `task_send/2` already calls
`sched_promote()`, which ends in `sched_wake(owner)`, so the wakeup was
there. One turn of `sched_run()`'s loop is now `sched_step()`, which both
use, and `sched_wait()` takes the extra deadline. `sched_promote()` on a
root query only wakes the thread and never queues the query: a calloc'd
query starts at `SCHED_READY`, which is 0, and is left alone. Builds
without `USE_POLL` (freestanding, WASI, Windows) run the tasks too but
still look for a send from another thread every 5 ms, having no wake pipe.
A receive inside `with_output_to/2` works (tested); `format/2` has no
`~@`. Tests: `tests/sundry/task_root_recv.pl` and
`tests/misc/task_root_recv_threads.pl`. skynet is unchanged (82.86G
instructions before, 82.93G after).

The same half has to stop a task actor dying with its spawner (first
finding). Done 2026-12-09: a task that ends while its
own tasks still run is kept, not destroyed, until the last of them ends,
and the last one out takes it, and any kept ancestor left with nothing,
too. Keeping it means it is unregistered at once, so a send or cancel
misses as for any ended task, and it lets go of its mutexes, which a child
may be waiting for. About 30 lines in `sched_run()`'s reap and a flag on
the query. Children run to the end and their own death paths run, so links
hear them; nothing is cancelled. It applies to every task, actors or not.
`samples/skynet_tasks.pl` (1.11M actors) is unchanged: 83.17G instructions
before, 82.70G to 83.18G after, the usual layout split.

This replaces an earlier idea, hanging actors on a per-thread host query,
which would have taken them out of their spawner's subtree, so
`spawn, task_wait` from a directive, which `tests/sundry/task_actors.pl`
uses, would return at once. Keeping the spawner leaves the subtree as it
is: `task_wait/0` still means "until my own work is done", and now that
includes work that outlives the task that started it. Two costs. A kept
task holds its memory, about 21 KB, until its last descendant ends, so a
short-lived spawner of a long-lived actor costs that much for the actor's
life. And `task_wait/0` in a root waits for such descendants, where it used
to return once they had been destroyed. Tasks still end with the directive
or thread whose subtree they are in, which is the right unit (Erlang's is
the node).

The receive change is worth doing alone. It removes the 340× latency and
the starvation, and a directive that spawns a task actor and waits for its
answer starts to work. The keeping fix, done, was worth doing alone too,
as a bug fix for `library(actors/tasks)`.

*Prolog half.* One library, `library(actors)`, with the names of
`library(actors/threads)` (`actor_spawn/2,3`, `actor_send/2`,
`actor_recv/1,2`, `actor_link/1`, `actor_unlink/1`, `supervisor_*`) and task
ids as Pids for both backends. `actor_spawn(G, Pid, [thread(true)])` puts an
actor on a thread of its own; the default is a task. A thread-backed actor's
body calls `task_self/1` and sends its id back before it waits for
`'$actor_go'`. The wait stays: without it the actor can die before the
spawner installs a link. Its `at_exit` goal runs on its root query
(`execute(t->q, ...)`, `bif_threads.c`), which is the registered one, so
marking it down there works as `'$task_actor_down'/0` does for tasks. One
link table, one monitor table, one death path, one supervisor that can
watch both kinds.

`library(actors/tasks)` becomes a shim of renames with no change in
behaviour, its Pids already being task ids, spawning on the caller as now. `library(actors/threads)` is
the decision: as a shim, its Pids become task ids, and code that passes a
Pid to `thread_cancel/1`, `thread_join/2` or `thread_property/2` stops
working. `tests/misc/thread_actors.pl` does all three. The new library would
offer `actor_cancel/1` and `actor_alive/1` (item 8) instead. The other
choice is to leave `library(actors/threads)` as it is and let it fall behind.
The shim is less code to keep; the freeze breaks nobody. Either way the old
libraries keep trapping exits (item 4).

`library(actors)` was this library's name until phase 5 renamed it, so
the name is free and familiar. NOTHREADS builds (WASI, cosmo) get task
actors only; `thread(true)` there raises the same error `thread_create/3`
does, and the tests gate on the `threads` flag.

**Size and risk.** C about 80 lines for the receive and 30 for keeping a
finished task; Prolog a net reduction, about 445 lines in two libraries
becoming about 300 in one plus two short shims. Tests: the current
`task_actors.pl` and `thread_actors.pl` pass unchanged against the shims,
plus a root that spawns and receives without `task_wait`, a round trip
between thread roots under 1 ms, a grandchild actor that outlives its
spawner and still notifies its links, and one supervisor over a thread
child and a task child. Medium risk, highest of the list: the C half runs
the scheduler from a root's builtin, as `task_wait/0` does, wakes across
threads, and changes which query owns an actor. Run `make misc` and both
suites under ASan.

**Recommendation: do, first.** The C half now; the Prolog half as the
release that also carries 1 and 4.

Prolog half done 2026-12-09 as `library(actors)`, with
`library(actors/threads)` frozen (decided). `library(actors/tasks)` was left
as it is too, rather than made a shim, so neither old library changes
behaviour; a shim can follow. Building it turned up one more C bug: a thread
blocked in a non-task `task_recv/2` never saw `thread_cancel/1` or
`thread_signal/2`, so a thread actor could not be killed while it waited.
The receive now checks for both, and `alert_thread()` wakes the scheduler's
pipe. Tests: `tests/sundry/actors.pl` (32 cases) and
`tests/misc/actors_threads.pl` (11).

### 7. Timers

**What is there.** No `send_after`. `'$alarm'/2` exists per thread for
`call_with_time_limit/2`, and `alarm/4` does not. A timer can be had today
as a task that sleeps and sends; measured, each pending one costs about
21 KB of RSS and 2 µs to create.

**Elsewhere.** SWI's `alarm/4` runs a goal in the calling thread after a
delay, as a signal, and `remove_alarm/1` cancels it; `send_after` there is
`alarm(T, thread_send_message(P, M), Id, [remove(true)])`. Erlang's
`erlang:send_after/3` and `cancel_timer/1` keep timers in the runtime,
apart from any process.

**Design.** Two ways, and the measurement decides between them.

- *Prolog over a task:* `actor_send_after(+Seconds, +Pid, +Msg, -TRef)`
  makes a task that runs `(sleep(S), actor_send(Pid, Msg))`, and
  `actor_cancel_timer(+TRef)` is `task_cancel/1`, failing if the timer has
  already fired. Task ids are never reused, so a stale TRef cannot cancel
  someone else's timer. Probed on main, a timer made by a task actor that
  then ends normally never fires, because it is destroyed with its creator
  (first finding); Erlang's timers outlive whoever set them. With item 6's
  keeping fix a plain `task_create/2` child outlives its creator, and the
  `timer_outlives_maker` test in `tests/sundry/task_actors.pl` shows it
  firing. About 15 lines.
  The timer fires
  while its thread runs its scheduler, which after item 6's C half
  includes a root waiting in a receive. At 21 KB each this is fine for
  hundreds of timers and poor for hundreds of thousands.
- *C on the timer heap:* each scheduler gets a second heap of message
  entries (deadline, target id, ref, copied cells), expired in
  `sched_expire_timers()` through `task_send/2`'s delivery code. A few
  dozen bytes plus the message per timer. About 150 lines of C, with the
  cross-thread care `task_send/2` already takes, and the same limit: it
  fires only while the owning thread runs its scheduler.

The 21 KB is also worth a look of its own, since it is what every task
costs, skynet's included; but that is a separate question.

**Size and risk.** Prolog: 15 lines after item 6's keeping fix, tests for a timer that
fires once, one that fires after the actor that set it has ended, one
cancelled before firing, a cancel after firing that fails, a timer to a
dead actor dropped, and 1,000 timers delivered in deadline order. Low risk.
C: 150 lines, medium risk. Thousands of pending timer tasks would also have
met the quadratic `sched_release()` (fourth finding) when their thread
ended; that is fixed.

**Recommendation: do the Prolog form; defer the C heap** until a program
needs thousands of timers pending at once.

Done 2026-12-09 in `library(actors)`: `actor_send_after/4` and
`actor_cancel_timer/1`, as above, with a negative delay a domain error.
A timer that fired had not always ended when its message arrived, so a
cancel then still found it alive and succeeded; the timer now marks
itself down (`'$task_actor_down'`) just before it sends, so that cancel
fails. On the timer's own thread that is exact; a cancel from another
thread can still cross a send already under way, which would need the
two to test and set under one lock in C. The deadline is taken at the
call: a timer's task first runs only when its thread next runs its
tasks, so a delay slept from there was stretched by whatever the setter
did first (a 40 ms frame clock in `samples/fireflies.pl` ran at 52). The
tests are those listed, with 500 timers 3 ms apart from a quarter of a
second out: the timer heap keys on whole milliseconds and a task's sleep
truncates, so timers 2 ms apart can tie, and timers already due when
their thread first runs them skip the heap and fire in the order they
were set.

The C heap was done on 2026-12-10, for timers to a Pid (to-do 44).
`'$task_send_after'/4` puts a due time, in µs on the monotonic clock, and
a copy of the message on the setting thread's scheduler, and
`sched_step()` sends it through `task_send/2`'s delivery once it is due.
`'$task_cancel_timer'/1` takes it off under the scheduler's lock from any
thread, so a cancel that succeeds always stops the message. A timer to a
name stays a task, as the name is looked up when it fires. Refs come from
the thread's task ids, and a thread's timers are dropped when it ends.
Against v4.0.35: 100,000 set and cancelled without yielding went from
239 ms and 2.1 GB to about 80 ms and 11 MB, a million from 2.6 s and
5.7 GB to about 0.75 s and 11 MB, and 100,000 pending and received from
561 ms and 2.5 GB to about 360 ms and 29 MB. A zero delay to the top level
takes 1 µs, not 2.5 ms. Due timers go in deadline order, and none fires
early, where a truncated sleep could fire 0.3 ms early. The scheduler's
deadlines and receive timeouts moved to the monotonic clock first.

### 8. Introspection

**What is there.** `'$task_alive'/1`, private. `thread_property(T,
status(S))`. `message_queue_property/2` for explicit queues and, since
the third finding was fixed, a thread's own queue. Links live in private
facts. Task mailboxes have no size.

**Elsewhere.** SWI has `thread_property/2`, `message_queue_property/2`
including a thread's queue, and `thread_statistics/3`. Erlang has
`is_process_alive/1`, `process_info/2` (`message_queue_len`, `links`,
`monitors`, `registered_name`), `processes/0` and `registered/0`.

**Design.**

- C: a mailbox length kept on the query, counted on push and remove under
  the scheduler lock that already guards the list, and read by a private
  `'$task_mailbox_size'(Pid, N)`. The read takes the owner's `tasks_guard`,
  as `'$task_alive'/1` does, so the query cannot be destroyed under it; but
  that lock does not guard the count, so the read also takes the scheduler
  lock, or the count is an atomic. About 30 lines.
- C (done 2026-12-09): `message_queue_property(Thread, size(N))`
  answering for a thread's own queue, as SWI does. A thread is already
  accepted where a queue is expected by `thread_send_message/2`, so this
  is consistency. About 10 lines, and either this or a correction to
  item 8 in the list.
- Prolog: `actor_alive(+Pid)` and `actor_property(+Pid, ?Prop)` with
  `mailbox_size(N)`, `links(L)`, `monitors(L)`, `monitored_by(L)`,
  `name(N)`, `trap_exit(B)` and `backend(thread|task)`, all from the C
  above or the library's own facts.
- Deferred: a list of live actors. It needs either an assert and retract
  per actor, which skynet would feel, or a C walk over every thread's task
  registry with an actor bit on the query. Neither is worth it without a
  use.

**Size and risk.** About 40 lines of C, 40 of Prolog, 60 of tests. Low risk.

**Recommendation: do**, except the live-actor list.

Done 2026-12-09: `'$task_mailbox_size'/2` in C, under the same locks as a
send, and `actor_alive/1` and `actor_property/2` in `library(actors)`.
Tests for both items: `tests/sundry/actors_names.pl` (30 cases) and five
more in `tests/misc/actors_threads.pl`. Soaking that file found a race left
by step 3: `actor_monitor/2` asserted the monitor before the watch, so a
target dying on another thread between the two left the watch behind. The
watch now goes in first.

### 9. More supervision

**What is there.** `one_for_one`, a restart budget (`max_restarts(N)` in
`period(S)`), every child permanent, children fixed at start,
`supervisor_stop/1` cancelling them at once, and since 2026-12-08 a
supervisor that gives up ending with `exception(max_restarts)`. A
supervisor can already be a child of another, and its death reaches the
parent as an exit, but a dying supervisor does not take its children with
it until item 4.

**Elsewhere.** Nothing in SWI, Scryer or GNU. OTP has the three strategies
plus `simple_one_for_one`; child specs with restart (`permanent`,
`transient`, `temporary`) and shutdown (`brutal_kill`, a timeout, or
`infinity`); and `start_child`, `terminate_child`, `which_children`.

**Design.** Prolog, on the new library. A child is a goal, as now, or
`child(Id, Goal, Opts)` with `restart(permanent|transient|temporary)`,
`shutdown(Seconds|brutal)` and an optional `name(N)` (item 5). The
supervisor takes `strategy(one_for_one|one_for_all|rest_for_one)`.
`supervisor_start_child/2`, `supervisor_terminate_child/2` and
`supervisor_children/2` (Id-Pid pairs) are calls to the supervisor (item
2). A graceful shutdown sends `actor_exit(Child, shutdown)` (item 4),
waits for its `down` through a monitor (item 1) up to the grace, then
kills. `one_for_all` and `rest_for_one` must unlink and flush the exits of
the children they stop themselves, or each restart triggers the next.

Phase 4 already decided that OTP policies "want a real use case first".
Restart types are the exception: `transient` is what stops the restart of a
child that finished normally, which the 2026-12-08 notes name as the gap
now, and it is about 15 lines.

**Size and risk.** Restart types and named children: about 40 lines of
Prolog. All of it: 150 to 200 lines and as many of tests. Medium risk for
the strategies, through the exits a supervisor causes itself.

**Recommendation: do restart types and named children; defer the
strategies, dynamic children and graceful shutdown** under phase 4's rule.

Done 2026-12-09 in `library(actors)`: `child(Goal, Opts)` takes
`restart(permanent|transient|temporary)`, checked in the caller, and
`name(N)`, which stands in for the `Id` of `child(Id, Goal, Opts)`. A
child's death drops its name before its exit reaches the supervisor, so
the restart takes the name again. `transient` counts `true`, `shutdown`
and `shutdown(_)` as normal ends, as OTP does. Stopping a supervisor
still kills its children without waiting for them, so a named child's
name can outlast the supervisor's own `down` by a moment.

The rest done 2026-12-10, on request. `strategy(S)` takes
`one_for_one`, `one_for_all` or `rest_for_one`; the children a strategy
stops start again in their order, but temporary ones, and a restart of
several counts once against the budget. A death that is not restarted
touches no other child, as in OTP. The supervisor now stops children
one at a time, the last started first, and waits for each to be gone:
without `shutdown(T)` at once as `shutdown`, as before, and with it by
an exit signal `shutdown` that a trapping child has T seconds, or
`infinite`, to end on before it is killed. It unlinks a child before
stopping it and takes back any exit the child had already sent once its
`down` arrives, so a stop never reads as a death to restart.
`supervisor_start_child/3`, `supervisor_terminate_child/2` and
`supervisor_children/2` (Pid-Spec pairs, in the order started) are
calls to the supervisor. `child(Id, Goal, Opts)` was not needed: a
child is addressed by its Pid or its name. Nesting needed a goal that is
a supervisor, so `supervisor/2` is one, and a supervisor now ends, its
children stopped first, on an abnormal exit from a linked actor that is
not its child, as OTP's does when its parent goes: with
`shutdown(infinite)` a supervisor above stops it in turn, and one that
gives up is restarted, or makes the one above give up in turn. Tests in
`tests/sundry/actors_supervisors.pl` (36 cases) and one across kinds in
`tests/misc/actors_threads.pl`.

### 10. A server behaviour

**What is there.** Nothing.

**Elsewhere.** Nothing in SWI, Scryer or GNU. OTP's `gen_server`, the
most used behaviour, with `init`, `handle_call`, `handle_cast`,
`handle_info` and `terminate`.

**Design.** Prolog, over 1 and 2: `server_start(+Handler, +Arg, -Pid,
+Opts)`, where Handler is a closure called as `call(Handler, init(Arg,
S))`, `call(Handler, call(Req, From, S0, Result))`, `call(Handler,
cast(Msg, S0, S))`, `call(Handler, info(Msg, S0, S))` and `call(Handler,
terminate(Reason, S))`. Result is `reply(R, S)`, `noreply(S)` or
`stop(Reason, R, S)`. `server_call/4` is `actor_call/4`; `server_cast/2` a
tagged send. A closure rather than a module of callbacks keeps it
ordinary Prolog. The state is the loop's argument, so nothing here wants
global variables or in-place update.

**Size and risk.** About 60 lines of Prolog. Low risk once 1 and 2 exist.

**Recommendation: defer.** Write it first as a sample that exercises 1 to 3,
and make it a library when someone asks for one.

Done 2026-12-10 as a sample, `samples/actor_server.pl`, with a key-value
store as its handler and a tour of it. One change from the design: a cast
or an info answers `noreply(S)` or `stop(Reason, S)`, as OTP's do, rather
than a bare state, so any message can stop the server, and a call may
also answer `stop(Reason, S)`, leaving its caller an `actor_error`. A stop
with `true` ends the server normally and any other reason ends it as
`actor_exit/2` on itself would; a handler that throws or fails, or answers
with anything else, ends it as `exception(E)` or `false`. `terminate` runs
in all of these, but not for a server killed from outside, as a
supervisor's children are when it stops. `server(Handler, Arg)` is the
server as a goal, for a supervisor's child. Probed on task and thread
servers, and with 800,000 casts and calls the loop's peak RSS stays at
12 MB.

Made a library the same day, on request: `library(gen_server)`, with
`gen_server_start/3,4`, `gen_server_call/3,4`, `gen_server_cast/2`,
`gen_server_reply/2`, `gen_server_stop/1,3` and `gen_server/2`.
Three things came with it. A start returns once `init` has given the
first state, failing or raising as `init` did, as `start_link` does, and
`supervisor_start/2,3` and a supervisor's children wait the same way
through `'$actor_started'/1` and a multifile `'$sync_start'/1`. The
`'$started'` call that waits names the server's parent, and a server that
traps exits ends with its parent's exit after `terminate`, so a
supervisor's *shutdown(T)* reaches `terminate`. `gen_server_stop/1,3`
waits for the server to end. Tests in `tests/sundry/gen_server.pl` (34
cases) and a thread server in `tests/misc/actors_threads.pl`; the sample
is now a tour of the library.
Then Erlang's timeouts: *timeout(T)* for a start, which kills a server
still in `init` and raises `timeout_error(gen_server_start, Pid)`, and
idle timeouts, `reply(Reply, S, T)` and `noreply(S, T)`, after which
`info` gets `timeout` unless a message comes first.
Then `library(gen_statem)`, Erlang's gen_statem with
handle_event_function: a handler called as `event(Type, Content, S, D,
Result)`, the transitions `next_state`, `keep_state` and the rest, enter
events, and actions for replies, postponing, `next_event` and the three
timeouts. The timeouts are kept in the loop as the times they are due,
not as `actor_send_after/4` timers: a timer is a task, about 22 KB until
its thread next yields, and a machine working through a backlog with a
state timeout per transition grew to 2.2 GB in 100,000 transitions. As
due times it stays at 12.5 MB for 1,000,000, and a state timeout adds
about a quarter to a transition. A due timeout goes before messages
still waiting, as Erlang's zero timeouts do. Tests in
`tests/sundry/gen_statem.pl` (40 cases) and a thread machine in
`tests/misc/actors_threads.pl`; `samples/actor_lock.pl` is Erlang's code
lock.

## Decisions on record this touches

None of the ten brings back anything declined, but several come near:

- *setarg/3 and nb_setarg/3* (removed in v4.0.19): the server state in item
  10 is a loop argument, not updated in place.
- *Builtins moved to Prolog* (declined, Pi heap): everything in Prolog here
  is library code loaded by `use_module/1`, not `builtins.pl`, so the boot
  heap does not grow. Nothing moves out of C.
- *Shared thread, queue and mutex namespace* (intended): item 5 refuses
  actor names that would make a second, disagreeing namespace.
- *Globals per computation*: item 1's ref counter relies on them; nothing
  passes values between tasks through `nb_setval/2`.
- *Bucketized skiplist* (declined): item 8's deferred actor list would walk
  the per-thread task registries as they are, not change them.
- *Phase 3 option C and distribution* (deferred in `DESIGN-GUSTTO.md`):
  none of this needs either.
- *No experimental labels* (since v4.0.1): the new library ships without
  one.

## Suggested order

| Step | What | Where | Size |
|---|---|---|---|
| 0 | `sched_release()` quadratic unlink (done); `message_queue_property/2` on a thread's queue (done) | C | small, separate |
| 1 | Item 6, C half: a finished task is kept until its own tasks end (done); a non-task receive runs its tasks and waits on the wake pipe (done) | C | ~110 lines |
| 2 | Item 3: `any(Patterns)` in `task_recv/2`; item 2's `from(Pid)` (both done) | C | ~60 lines |
| 3 | Item 6, Prolog half, with items 1, 4 and 2: `library(actors)`, one release (done) | Prolog | ~450 lines with tests |
| 4 | Item 8 and item 5 (done) | C + Prolog | ~200 lines with tests |
| 5 | Item 7 over tasks; item 9's restart types and named children (done) | Prolog | ~150 lines with tests |
| 6 | Per-actor database writes, below (done) | C + Prolog | ~120 lines |
| 7 | Item 10 as a sample (done) | Prolog | ~140 lines |
| 8 | The rest of item 9 (done) | Prolog | ~200 lines with tests |
| later | Item 7's C heap, item 10 as a library, a live-actor list, reply aliases | | on demand |

Steps 0 to 2 are each worth having alone. They change behaviour only
where it is broken now, as the done part of step 1 did (a task's own tasks
outlive it instead of vanishing, so `task_wait/0` waits for them): a root's
receive starts running its own tasks. Step 3 is the one with a decision in it, whether
`library(actors/threads)` becomes a shim or freezes. Each step runs `make
test` and `make misc`, both under ASan, with thread parts of tests gated on
the `threads` flag.

## Open questions

- Shim or freeze for `library(actors/threads)` (item 6). Decided
  2026-12-09: freeze, and the docs mark it and `library(actors/tasks)`
  deprecated for `library(actors)`. Both removed 2026-12-17.
- Whether a kept task should give back most of its memory while it waits
  (item 6). It needs only its place in the tree; the fix keeps all of
  it, about 21 KB.
- Whether a directive's tasks should outlive the directive. Today a
  directive that creates tasks and never waits or receives ends without
  running them; the keeping fix does not change that.
- The error terms for a failed call (item 2): `timeout_error(actor_call,
  Pid)` and `actor_error(Pid, Reason)` are proposals. Decided 2026-12-09:
  as proposed.
- Whether `false`, a goal that failed, counts as an abnormal exit for
  propagation (item 4). Erlang has no failure; treating it as abnormal is
  the safer default. Decided 2026-12-09: abnormal.

## Per-actor database writes

Done 2026-12-09. A task actor asserted `'$actor_kind'(Pid, task)` when
spawned and retracted it when it died, and its death path made six more
database calls that nearly always found nothing. Each took the actors
module's lock, which every thread shares: in a profile of
`samples/skynet.pl` at size 1,000,000, div 10, the four threads spent
most of their samples waiting for it. The run took 4493 ms on four
threads and 6222 ms on one, a gain of only 1.4x, against 2010 and 4110
ms for the same tree over `library(actors/tasks)`, which kept no
per-actor facts.

Now `'$task_create_actor'/2` marks a task actor's query, which
`'$task_actor'/1` reads while it is alive, and only a thread actor keeps
a fact for its kind, `'$actor_thread'(Pid, T)`. Before the library
asserts any fact naming a Pid (a trap, a link at either end, a monitor
at either end, an exit reason, a name) `'$task_actor_facts'(Pid)` marks
its query, and `'$task_actor_down'/1` reports the mark as the actor goes
down, so the death path skips the database when nothing was marked. Both
go under the owner's `tasks_guard`, as `'$task_alive'/1` does, so a mark
made before a live answer is seen by the death path, and a fact asserted
after the actor went down is taken back by its asserter, as before.
Skynet now takes 2195 ms on four threads and 4930 ms on one, best of
three, a gain of 2.2x. On four threads the one wait then left in a profile was
the atom table's lock, which a meta-predicate call took to intern its
module's name. A module now interns its name once, when it is created,
and skynet takes 2131 ms on four threads and 4813 ms on one, best of
five, against 2209 and 5009 ms before.
