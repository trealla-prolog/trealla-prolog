:- module(gen_statem, [
	gen_statem_start/3,
	gen_statem_start/4,
	gen_statem_call/3,
	gen_statem_call/4,
	gen_statem_cast/2,
	gen_statem_reply/2,
	gen_statem_stop/1,
	gen_statem_stop/3,
	gen_statem/2
	]).

% A state machine behaviour over library(actors), as Erlang's gen_statem
% with handle_event_function: a loop that keeps a state and data and hands
% each event to a handler, a closure called with one more argument as
%
%	init(Arg, Result)                   Result is ok(S, D) or ok(S, D, Actions)
%	event(Type, Content, S, D, Result)  an event in state S with data D
%	state_enter                         succeeds to have enter events
%	terminate(Reason, S, D)             last, when the machine stops, unless killed; it may fail
%
% Type is call(From), cast, info, timeout, state_timeout, timeout(Name),
% internal, or enter with the state left as Content. Result is one of
%
%	next_state(S, D)       next_state(S, D, Actions)
%	keep_state(D)          keep_state(D, Actions)
%	keep_state_and_data    keep_state_and_data(Actions)
%	stop(Reason)           stop(Reason, D)
%	stop_and_reply(Reason, Replies)    stop_and_reply(Reason, Replies, D)
%
% and an action one of
%
%	reply(From, Reply)          answers a call
%	postpone                    keeps this event until the state changes
%	next_event(Type, Content)   handles an event next, before any message
%	state_timeout(T, Content)   a state_timeout event in T seconds, unless the state changes first
%	timeout(T, Content)         a timeout event in T seconds, unless another event comes first
%	timeout(Name, T, Content)   a timeout(Name) event in T seconds, until set again
%
% A T of infinite cancels that timeout, and a timeout that is due is
% handled before any message still waiting. A state change retries the
% postponed events, oldest first, after the enter event and any
% next_event ones. An enter event cannot change the state, postpone or
% add events. A start returns once init has given its result, before the
% enter event or the events it sets off, as Erlang's does. Stopping is as
% library(gen_server)'s, and so are the parent and gen_statem_stop/1,3.

:- use_module(library(actors)).
:- use_module(library(lists)).

:- meta_predicate(gen_statem_start(1, ?, -)).
:- meta_predicate(gen_statem_start(1, ?, -, +)).
:- meta_predicate(gen_statem(1, ?)).

:- multifile(actors:'$sync_start'/1).

actors:'$sync_start'(gen_statem(_, _)).

gen_statem_start(H, Arg, Pid) :- gen_statem_start(H, Arg, Pid, []).

gen_statem_start(H, Arg, Pid, Opts) :-
	must_be(list, Opts),
	(	select(timeout(T), Opts, SOpts) -> '$sm_check_time'(T, gen_statem_start/4)
	;	T = infinite, SOpts = Opts
	),
	actor_spawn(gen_statem(H, Arg), Pid, SOpts),
	catch(actors:'$actor_started'(Pid, T), E, '$sm_not_started'(E, Pid)).

'$sm_not_started'(error(actor_error(Pid, false), _), Pid) :- !,
	ignore(actor_recv(exit(Pid, _), [timeout(0)])),
	fail.
'$sm_not_started'(error(timeout_error(actor_call, Pid), _), Pid) :- !,
	actor_unlink(Pid),
	actor_monitor(Pid, Ref),
	actor_exit(Pid, kill),
	actor_recv(down(Ref, Pid, _)),
	ignore(actor_recv(exit(Pid, _), [timeout(0)])),
	throw(error(timeout_error(gen_statem_start, Pid), gen_statem_start/4)).
'$sm_not_started'(E, Pid) :-
	( actors:'$actor_cancel_ball'(E) -> true ; ignore(actor_recv(exit(Pid, _), [timeout(0)])) ),
	throw(E).

'$sm_check_time'(T, Ctx) :-
	(	T == infinite -> true
	;	number(T) -> ( T < 0 -> throw(error(domain_error(not_less_than_zero, T), Ctx)) ; true )
	;	var(T) -> throw(error(instantiation_error, Ctx))
	;	throw(error(type_error(number, T), Ctx))
	).

gen_statem_call(Server, Request, Reply) :- actor_call(Server, Request, Reply).

gen_statem_call(Server, Request, Reply, Timeout) :- actor_call(Server, Request, Reply, Timeout).

gen_statem_cast(Server, Msg) :- actor_send(Server, '$gen_cast'(Msg)).

gen_statem_reply(From, Reply) :- actor_reply(From, Reply).

gen_statem_stop(Server) :- gen_statem_stop(Server, true, infinite).

gen_statem_stop(Server, Reason, Timeout) :-
	actors:'$actor_resolve'(Server, Id, gen_statem_stop/3),
	'$actor_pid'(Id, Pid),
	'$sm_check_time'(Timeout, gen_statem_stop/3),
	( Timeout == infinite -> Opts = [] ; Opts = [timeout(Timeout)] ),
	actor_monitor(Id, Ref),
	actor_send(Id, '$gen_stop'(Reason)),
	(	actor_recv(down(Ref, _, Why), Opts)
	->	(	Why == noproc -> throw(error(existence_error(actor, Server), gen_statem_stop/3))
		;	Why == Reason -> true
		;	Reason == kill, Why == killed -> true
		;	throw(error(actor_error(Pid, Why), gen_statem_stop/3))
		)
	;	actor_demonitor(Ref, [flush]),
		throw(error(timeout_error(gen_statem_stop, Pid), gen_statem_stop/3))
	).

% The machine as a goal, for a supervisor's child. C is c(H, Parent, Enter,
% Begun), the parent unbound until a '$started' call names it, and Begun
% until the machine first takes a message. The loop carries
% the state S and data D, Q the events to handle before any message, P
% those postponed in this state, Tm the timeouts as tm(State, Named) with
% each At-Content, At a time, and ET the event timeout, t(T, Content) or
% none, which becomes EA, At-Content or none, while waiting.

gen_statem(H, Arg) :-
	call(H, init(Arg, Init)),
	(	var(Init) -> throw(error(instantiation_error, gen_statem/2))
	;	Init = ok(S, D) -> As = []
	;	Init = ok(S, D, As) -> true
	;	throw(error(domain_error(gen_statem_init, Init), gen_statem/2))
	),
	( catch(call(H, state_enter), _, fail) -> Enter = true ; Enter = false ),
	C = c(H, _, Enter, _),
	'$sm_ack'(C),
	'$sm_apply'(init, keep_state_and_data(As), none, C, S, D, [], [], tm(none, []), none).

% Answers a start's '$started' call as soon as it has come, ahead of the
% events and timeouts init sets off. Once the machine takes a message it
% would meet the call in turn anyway, so the search stops.

'$sm_ack'(C) :-
	arg(2, C, Parent),
	arg(4, C, Begun),
	(	var(Parent),
		var(Begun),
		actor_recv('$call'(From, '$started'), [timeout(0)])
	->	From = '$from'(Parent, _),
		actor_reply(From, ok)
	;	true
	).

'$sm_next'(C, S, D, [E|Q], P, Tm, _) :-
	!,
	'$sm_ack'(C),
	'$sm_handle'(E, C, S, D, Q, P, Tm).
'$sm_next'(C, S, D, [], P, Tm, ET) :-
	(	ET = t(T, Content)
	->	'$monotonic_time'(Now),
		At is Now + T,
		EA = At-Content
	;	EA = none
	),
	'$sm_wait'(C, S, D, P, Tm, EA).

% Handles the earliest timeout that is due, else waits for a message until
% the next one is.

'$sm_wait'(C, S, D, P, Tm, EA) :-
	'$sm_ack'(C),
	'$monotonic_time'(Now),
	'$sm_due'(Tm, EA, Now, Due),
	(	Due = due(E, Tm1)
	->	'$sm_handle'(E, C, S, D, [], P, Tm1)
	;	Due = wait(W)
	->	(	actor_recv(Msg, [timeout(W)])
		->	arg(4, C, true),
			'$sm_msg'(Msg, C, S, D, P, Tm, EA)
		;	'$sm_wait'(C, S, D, P, Tm, EA)
		)
	;	actor_recv(Msg),
		arg(4, C, true),
		'$sm_msg'(Msg, C, S, D, P, Tm, EA)
	).

'$sm_due'(tm(St, Gt), EA, Now, Due) :-
	( St = At0-C0 -> L0 = [At0-state_timeout(C0)] ; L0 = [] ),
	( EA = At1-C1 -> L1 = [At1-timeout(C1)|L0] ; L1 = L0 ),
	'$sm_named_due'(Gt, L1, L),
	(	L == []
	->	Due = none
	;	keysort(L, [At-K|_]),
		(	At =< Now
		->	'$sm_fire'(K, tm(St, Gt), E, Tm1),
			Due = due(E, Tm1)
		;	W is At - Now,
			Due = wait(W)
		)
	).

'$sm_named_due'([], L, L).
'$sm_named_due'([Name-(At-C)|Gt], L0, L) :- '$sm_named_due'(Gt, [At-named(Name, C)|L0], L).

'$sm_fire'(state_timeout(C), tm(_, Gt), state_timeout-C, tm(none, Gt)).
'$sm_fire'(timeout(C), Tm, timeout-C, Tm).
'$sm_fire'(named(Name, C), tm(St, Gt0), timeout(Name)-C, tm(St, Gt)) :-
	select(Nm-_, Gt0, Gt),
	Nm == Name,
	!.

'$sm_msg'('$call'(From, '$started'), C, S, D, P, Tm, EA) :-
	!,
	arg(2, C, Parent),
	( var(Parent) -> From = '$from'(Parent, _) ; true ),		% actor_call/4's From
	actor_reply(From, ok),
	'$sm_wait'(C, S, D, P, Tm, EA).
'$sm_msg'('$gen_stop'(Reason), C, S, D, _, _, _) :-
	!,
	'$sm_stop'(C, Reason, S, D).
'$sm_msg'(exit(F, Reason), C, S, D, _, _, _) :-
	arg(2, C, Parent),
	F == Parent,
	!,
	'$sm_stop'(C, Reason, S, D).
'$sm_msg'('$call'(From, Request), C, S, D, P, Tm, _) :-
	!,
	'$sm_handle'(call(From)-Request, C, S, D, [], P, Tm).
'$sm_msg'('$gen_cast'(Msg), C, S, D, P, Tm, _) :-
	!,
	'$sm_handle'(cast-Msg, C, S, D, [], P, Tm).
'$sm_msg'(Msg, C, S, D, P, Tm, _) :-
	'$sm_handle'(info-Msg, C, S, D, [], P, Tm).

'$sm_handle'(Type-Content, C, S, D, Q, P, Tm) :-
	arg(1, C, H),
	'$sm_call'(H, event(Type, Content, S, D, Result), S, D),
	'$sm_apply'(event, Result, Type-Content, C, S, D, Q, P, Tm, none).

% A handler that throws or fails gets its terminate first, but not when the
% machine is being killed, which lands as a cancel.

'$sm_call'(H, Goal, S, D) :-
	(	catch(call(H, Goal), E, '$sm_crash'(H, E, S, D))
	->	true
	;	ignore(call(H, terminate(false, S, D))),
		fail
	).

'$sm_crash'(H, E, S, D) :-
	(	E \= unwind(_), \+ actors:'$actor_cancel_ball'(E)
	->	ignore(call(H, terminate(exception(E), S, D)))
	;	true
	),
	throw(E).

'$sm_bad'(Formal, C, S, D) :-
	E = error(Formal, gen_statem/2),
	arg(1, C, H),
	ignore(call(H, terminate(exception(E), S, D))),
	throw(E).

% Applies a handler's Result to event E in state S. Kind is init, event or
% enter; ET0 is the event timeout an enter event starts from.

'$sm_apply'(Kind, Result, E, C, S, D, Q, P, Tm, ET0) :-
	'$sm_result'(Result, S, D, N, C),
	(	N = stop(Reason, D1, Replies)
	->	'$sm_replies'(Replies, Result, C, S, D),
		'$sm_stop'(C, Reason, S, D1)
	;	N = trans(S1, D1, As0),
		( Kind == enter, S1 \== S -> '$sm_bad'(domain_error(gen_statem_enter_result, Result), C, S, D) ; true ),
		(	var(As0) -> '$sm_bad'(instantiation_error, C, S, D)
		;	is_list(As0) -> As = As0
		;	As = [As0]
		),
		'$sm_actions'(As, Kind, C, S, D, a(false, [], none, ET0, []), a(Pp, NeR, St, ET1, GtR)),
		reverse(NeR, Ne),
		reverse(GtR, Gt),
		( Pp == true -> append(P, [E], P1) ; P1 = P ),
		(	Kind == event, S1 \== S
		->	Tm = tm(_, Gt0),
			Tm1 = tm(none, Gt0),
			append(P1, Q, Q0),
			append(Ne, Q0, Q1),
			P2 = []
		;	Tm1 = Tm,
			append(Ne, Q, Q1),
			P2 = P1
		),
		'$sm_set_state'(St, Tm1, Tm2),
		'$sm_set_named'(Gt, Tm2, Tm3),
		(	Kind \== enter, ( Kind == init ; S1 \== S ), arg(3, C, true)
		->	( Kind == init -> Old = S1 ; Old = S ),
			arg(1, C, H),
			'$sm_call'(H, event(enter, Old, S1, D1, R2), S1, D1),
			'$sm_apply'(enter, R2, none, C, S1, D1, Q1, P2, Tm3, ET1)
		;	( Q1 == [] -> ET = ET1 ; ET = none ),
			'$sm_next'(C, S1, D1, Q1, P2, Tm3, ET)
		)
	).

'$sm_result'(R, S, D, N, C) :-
	(	var(R) -> '$sm_bad'(instantiation_error, C, S, D)
	;	'$sm_norm'(R, S, D, N0) -> N = N0
	;	'$sm_bad'(domain_error(gen_statem_result, R), C, S, D)
	).

'$sm_norm'(next_state(S, D), _, _, trans(S, D, [])).
'$sm_norm'(next_state(S, D, As), _, _, trans(S, D, As)).
'$sm_norm'(keep_state(D), S, _, trans(S, D, [])).
'$sm_norm'(keep_state(D, As), S, _, trans(S, D, As)).
'$sm_norm'(keep_state_and_data, S, D, trans(S, D, [])).
'$sm_norm'(keep_state_and_data(As), S, D, trans(S, D, As)).
'$sm_norm'(stop(Reason), _, D, stop(Reason, D, [])).
'$sm_norm'(stop(Reason, D), _, _, stop(Reason, D, [])).
'$sm_norm'(stop_and_reply(Reason, Rs), _, D, stop(Reason, D, Rs)).
'$sm_norm'(stop_and_reply(Reason, Rs, D), _, _, stop(Reason, D, Rs)).

'$sm_replies'(Rs0, Result, C, S, D) :-
	(	var(Rs0) -> '$sm_bad'(instantiation_error, C, S, D)
	;	is_list(Rs0) -> Rs = Rs0
	;	Rs = [Rs0]
	),
	(	forall(member(R, Rs), (nonvar(R), R = reply(_, _)))
	->	forall(member(reply(From, Reply), Rs), actor_reply(From, Reply))
	;	'$sm_bad'(domain_error(gen_statem_result, Result), C, S, D)
	).

% The actions in order: replies go at once, the rest are gathered as
% a(Postpone, NextEvents, StateTimeout, EventTimeout, Named), the lists
% reversed.

'$sm_actions'([], _, _, _, _, A, A).
'$sm_actions'([X|Xs], Kind, C, S, D, A0, A) :-
	(	'$sm_action'(X, Kind, A0, A1)
	->	'$sm_actions'(Xs, Kind, C, S, D, A1, A)
	;	'$sm_bad'(domain_error(gen_statem_action, X), C, S, D)
	).

'$sm_action'(X, _, _, _) :- var(X), !, fail.
'$sm_action'(reply(From, Reply), _, A, A) :- actor_reply(From, Reply).
'$sm_action'(postpone, event, a(_, Ne, St, ET, Gt), a(true, Ne, St, ET, Gt)).
'$sm_action'(next_event(Type, Content), Kind, a(Pp, Ne, St, ET, Gt), a(Pp, [Type-Content|Ne], St, ET, Gt)) :-
	Kind \== enter,
	nonvar(Type).
'$sm_action'(state_timeout(T, Content), _, a(Pp, Ne, _, ET, Gt), a(Pp, Ne, set(T, Content), ET, Gt)) :-
	'$sm_time'(T).
'$sm_action'(timeout(T, Content), _, a(Pp, Ne, St, _, Gt), a(Pp, Ne, St, ET, Gt)) :-
	'$sm_time'(T),
	( T == infinite -> ET = none ; ET = t(T, Content) ).
'$sm_action'(timeout(Name, T, Content), _, a(Pp, Ne, St, ET, Gt), a(Pp, Ne, St, ET, [Name-set(T, Content)|Gt])) :-
	'$sm_time'(T).

'$sm_time'(T) :- ( T == infinite -> true ; number(T), T >= 0 ).

% Timeouts are kept as the time they are due on the monotonic clock, so a
% state change or a new setting only drops them, and a change of the wall
% clock moves none.

'$sm_set_state'(none, Tm, Tm).
'$sm_set_state'(set(T, Content), tm(_, Gt), tm(St, Gt)) :-
	'$sm_at'(T, Content, St).

'$sm_set_named'([], Tm, Tm).
'$sm_set_named'([Name-set(T, Content)|Sets], tm(St, Gt0), Tm) :-
	( select(Nm-_, Gt0, Gt1), Nm == Name -> true ; Gt1 = Gt0 ),
	'$sm_at'(T, Content, At),
	( At == none -> Gt = Gt1 ; Gt = [Name-At|Gt1] ),
	'$sm_set_named'(Sets, tm(St, Gt), Tm).

'$sm_at'(infinite, _, none) :- !.
'$sm_at'(T, Content, At-Content) :-
	'$monotonic_time'(Now),
	At is Now + T.

% Any reason but true ends the machine as an exit signal to itself would,
% so it stops trapping first, or throws it from a plain goal, which no
% signal can end.

'$sm_stop'(C, Reason, S, D) :-
	arg(1, C, H),
	ignore(call(H, terminate(Reason, S, D))),
	task_self(Me),
	(	Reason == true
	->	true
	;	\+ actors:'$actor_kind'(Me, _)
	->	throw(Reason)
	;	actor_flag(trap_exit, false),
		actor_exit(Me, Reason),
		actor_recv('$gen_never')
	).

:- help(gen_statem_start(+callable,+term,-integer), [iso(false)]).
:- help(gen_statem_start(+callable,+term,-integer,+list), [iso(false)]).
:- help(gen_statem_call(+integer,+term,?term), [iso(false)]).
:- help(gen_statem_call(+integer,+term,?term,+number), [iso(false)]).
:- help(gen_statem_cast(+integer,+term), [iso(false)]).
:- help(gen_statem_reply(+term,+term), [iso(false)]).
:- help(gen_statem_stop(+integer), [iso(false)]).
:- help(gen_statem_stop(+integer,+term,+number), [iso(false)]).
:- help(gen_statem(+callable,+term), [iso(false)]).
