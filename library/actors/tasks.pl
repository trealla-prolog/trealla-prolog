:- module(tasks, [
	task_actor_spawn/2,
	task_actor_spawn/3,
	task_actor_self/1,
	task_actor_send/2,
	task_actor_recv/1,
	task_actor_recv/2,
	task_actor_link/1,
	task_actor_unlink/1,
	task_supervisor_start/2,
	task_supervisor_start/3,
	task_supervisor_stop/1
	]).

% Deprecated: use library(actors), which has these actors on tasks or
% threads under one kind of Pid. Kept, frozen, for code that uses it.
%
% Actors on tasks rather than threads - same shape as library(actors/threads),
% different backend, so skynet-sized actor counts stay off the OS
% thread ceiling. Pid is a qid (task_self/1, task_create/2), not a
% thread id: the two libraries' Pids are not interchangeable, and
% neither is a drop-in replacement for the other - see
% docs/DESIGN-GUSTTO.md phase 5 for why both are kept.
%
% No handshake needed for spawn+link atomicity, unlike the thread
% version: tasks on one OS thread run cooperatively, so a freshly
% task_create/2'd child provably has not run a single instruction by
% the time task_create/2 returns - nothing yields between the spawn and
% the link below. A short-lived thread can die before its creator
% installs a link; a short-lived task cannot outrun code that has not
% yielded yet. With task_time_slice set a task can be preempted between
% any two goals, so the spawn and the link, and each pair of link
% updates, go inside sig_atomic/1, which a slice does not interrupt.
%
% task_recv/1 does not block (it never did, even before GUSTTO) and still
% does not - task_actor_recv/1,2 use task_recv/2 instead, which parks the
% task (do_yield(), the same mechanism thread_get_message/3's blocking
% form uses) rather than spinning. No CPU spent polling: a task
% waiting on a message costs nothing until task_send/2 wakes it, or its
% timeout elapses.

:- use_module(library(lists)).

:- dynamic('$task_actor_link'/2).		% when A dies, tell B

% Held while a link is added, so tasks of two threads linking each other at
% once make one link. Tasks of one thread need only sig_atomic/1.

:- initialization(catch(mutex_create(_, [alias('$task_actor_links')]), _, true)).

task_actor_self(Pid) :- task_self(Pid).

% As in Erlang, a send to an actor that has ended succeeds and is dropped.

task_actor_send(Pid, Msg) :- catch(task_send(Pid, Msg), error(existence_error(task, _), _), true).

task_actor_recv(Msg) :- task_recv(Msg, []).

task_actor_recv(Msg, Opts) :- task_recv(Msg, Opts).

task_actor_spawn(Goal, Pid) :- task_actor_spawn(Goal, Pid, []).

% The actor starts with signals held, so even a cancel before its first
% goal waits until it is inside its catch/3, and its links still hear.

task_actor_spawn(Goal, Pid, Opts) :-
	sig_atomic((
		'$task_create_held'('$task_actor_body'(Goal), Pid),
		( memberchk(link(true), Opts) -> task_actor_link(Pid) ; true )
	)).

:- meta_predicate(task_actor_spawn(0,-)).
:- meta_predicate(task_actor_spawn(0,-,+)).

% Signals stay held, as the task started, everywhere but the actor's own
% goal. '$call_cleanup'/3 is the catcher rather than catch/3 because it
% also sees a cancel that a catch/3 in the goal already recovered from,
% which catch/3 frames further out skip.

'$task_actor_body'(Goal) :-
	task_self(Me),
	'$call_cleanup'('$task_actor_run'(Goal, R), E, '$task_actor_caught'(Me, E, R)),
	( R = exception(_) -> true ; '$task_actor_died'(Me, R) ).

'$task_actor_run'(Goal, R) :-
	'$sig_unblock'(0),
	( Goal -> '$sig_unblock'(1), R = true ; '$sig_unblock'(1), R = false ).

% A cancel is rethrown, as catch/3 would, so the task still ends.

'$task_actor_caught'(Me, E, R) :-
	'$sig_unblock'(1),
	(	'$task_actor_cancel'(E)
	->	'$task_actor_died'(Me, cancelled),
		throw(E)
	;	R = exception(E),
		'$task_actor_died'(Me, R)
	).

% The cancel's own ball, or the '$abort' one it becomes once a catch/3
% in the goal has recovered from it. Compared, not unified, so a ball of
% the goal's own with variables in it is not taken for one.

'$task_actor_cancel'(E) :- E == error(unwind(abort), task_cancel/1), !.
'$task_actor_cancel'(error(A, _)) :- nonvar(A), functor(A, '$abort', _).

% Links come in pairs, so with no Me-Other fact there is nothing to do,
% and a link made from now on finds Me down and sends itself noproc.
% Both directions go before any notice, so whoever gets one finds none left.

'$task_actor_died'(Me, R) :-
	'$task_actor_down',
	(	'$task_actor_link'(Me, _)
	->	sig_atomic((
			findall(Other, retract('$task_actor_link'(Me, Other)), Others),
			retractall('$task_actor_link'(_, Me)),
			forall(member(Other, Others), task_actor_send(Other, exit(Me, R)))
		))
	;	true
	).

% Links are bidirectional: either death notifies the other. A Pid
% already down gets exit(Pid, noproc), from whichever side retracts the
% link first, so one notice either way. As in Erlang, links are a set:
% linking again changes nothing.

task_actor_link(Pid) :-
	(	integer(Pid) -> true
	;	var(Pid) -> throw(error(instantiation_error, task_actor_link/1))
	;	throw(error(type_error(integer, Pid), task_actor_link/1))
	),
	task_self(Me),
	(	sig_atomic('$task_actor_link_new'(Me, Pid))
	->	(	'$task_alive'(Pid)
		->	true
		;	retract('$task_actor_link'(Pid, Me))
		->	retractall('$task_actor_link'(Me, Pid)),
			task_actor_send(Me, exit(Pid, noproc))
		;	retractall('$task_actor_link'(Me, Pid))
		)
	;	true
	).

'$task_actor_link_new'(Me, Pid) :-
	(	current_prolog_flag(threads, true)
	->	with_mutex('$task_actor_links', '$task_actor_link_add'(Me, Pid))
	;	'$task_actor_link_add'(Me, Pid)
	).

'$task_actor_link_add'(Me, Pid) :-
	\+ '$task_actor_link'(Me, Pid),
	assertz('$task_actor_link'(Me, Pid)),
	assertz('$task_actor_link'(Pid, Me)).

task_actor_unlink(Pid) :-
	task_self(Me),
	sig_atomic((retractall('$task_actor_link'(Me, Pid)), retractall('$task_actor_link'(Pid, Me)))).

:- help(task_actor_spawn(+callable,-integer), [iso(false)]).
:- help(task_actor_spawn(+callable,-integer,+list), [iso(false)]).
:- help(task_actor_self(-integer), [iso(false)]).
:- help(task_actor_send(+integer,+term), [iso(false)]).
:- help(task_actor_recv(?term), [iso(false)]).
:- help(task_actor_recv(?term,+list), [iso(false)]).
:- help(task_actor_link(+integer), [iso(false)]).
:- help(task_actor_unlink(+integer), [iso(false)]).

% A minimal supervisor, straight port of library(actors/threads)'s:
% one_for_one, link to each child, restart the one that dies, with a
% restart budget - max_restarts(N) within period(Seconds), default 5
% in 5 - so a child that dies immediately on start spins forever
% instead of taking the supervisor down with it. Exhausting it stops
% the supervisor, which ends with exception(max_restarts). Every child
% is restarted however it ended, as OTP's default permanent children
% are. What made this port possible is task_cancel/1: the
% thread version leans on thread_cancel/1 to kill the children when
% stopping or when the budget is blown, and until task_cancel/1
% existed there was no equivalent for a task.
%
% One thing the port does not get for free: a thread-based supervisor
% runs in the background just by existing - it is a real, preemptively
% scheduled thread. A task-based one only makes progress while its
% owning thread drives the scheduler (task_wait/0, a blocking
% task_recv/2 or task_actor_recv/2, or a caller that keeps
% yielding it turns), so task_supervisor_start/2,3 called directly from
% a thread that then goes on to do other things leaves it starved -
% spawned, registered, never actually run. Host it on a thread of its
% own instead:
%
%   sup_host(Children, Opts, ReadyQid) :-
%       task_supervisor_start(Children, Sup, Opts),
%       task_send(ReadyQid, sup(Sup)),
%       task_wait.
%
%   task_self(Me), thread_create(sup_host(Children, Opts, Me), _, []),
%   task_recv(sup(Sup), [timeout(5.0)])
%
% which gets the supervisor and everything under it its own thread to
% run on indefinitely, exactly as a thread-based supervisor already
% has, while the caller stays free.

task_supervisor_start(Children, Sup) :- task_supervisor_start(Children, Sup, []).

task_supervisor_start(Children, Sup, Opts) :-
	( memberchk(max_restarts(M), Opts) -> true ; M = 5 ),
	( memberchk(period(P), Opts) -> true ; P = 5 ),
	task_actor_spawn('$task_sup_init'(Children, M, P), Sup).

task_supervisor_stop(Sup) :- task_actor_send(Sup, '$sup_stop').

'$task_sup_init'(Children, M, P) :-
	findall(Pid-G, (member(G, Children), task_actor_spawn(G, Pid, [link(true)])), Running),
	'$task_sup_loop'(Running, M, P, []).

'$task_sup_loop'(Running, M, P, Hist) :-
	task_actor_recv(Msg),
	'$task_sup_msg'(Msg, Running, M, P, Hist).

'$task_sup_msg'('$sup_stop', Running, _, _, _) :-
	!,
	forall(member(Pid-_, Running), catch(task_cancel(Pid), _, true)).

'$task_sup_msg'(exit(Pid, _), Running, M, P, Hist) :-
	!,
	(	selectchk(Pid-Goal, Running, Rest)
	->	get_time(Now),
		Cutoff is Now - P,
		include('$task_sup_recent'(Cutoff), Hist, Recent),
		length(Recent, N),
		(	N >= M
		->	forall(member(Other-_, Rest), catch(task_cancel(Other), _, true)),
			throw(max_restarts)
		;	task_actor_spawn(Goal, New, [link(true)]),
			'$task_sup_loop'([New-Goal|Rest], M, P, [Now|Recent])
		)
	;	'$task_sup_loop'(Running, M, P, Hist)
	).

'$task_sup_msg'(_, Running, M, P, Hist) :-
	'$task_sup_loop'(Running, M, P, Hist).

'$task_sup_recent'(Cutoff, T) :- T >= Cutoff.

:- help(task_supervisor_start(+list,-integer), [iso(false)]).
:- help(task_supervisor_start(+list,-integer,+list), [iso(false)]).
:- help(task_supervisor_stop(+integer), [iso(false)]).
