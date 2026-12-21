:- module(gen_server, [
	gen_server_start/3,
	gen_server_start/4,
	gen_server_call/3,
	gen_server_call/4,
	gen_server_cast/2,
	gen_server_reply/2,
	gen_server_stop/1,
	gen_server_stop/3,
	gen_server/2
	]).

% A server behaviour over library(actors), as Erlang's gen_server: a loop
% that keeps a state and hands each message to a handler, a closure called
% with one more argument as
%
%	init(Arg, S)                      the first state; throwing or failing stops the start
%	call(Request, From, S0, Result)   Result is reply(Reply, S), noreply(S),
%	                                  stop(Reason, Reply, S) or stop(Reason, S)
%	cast(Msg, S0, Result)             Result is noreply(S) or stop(Reason, S)
%	info(Msg, S0, Result)             any other message, and timeout; as for a cast
%	terminate(Reason, S)              last, when the server stops, unless killed; it may fail
%
% noreply(S) for a call leaves its caller waiting for a gen_server_reply/2.
% reply(Reply, S, T) and noreply(S, T) are reply/2 and noreply/1 with an
% idle timeout: if no message comes in T seconds, info gets timeout.
% A stop with Reason true ends the server normally, any other reason as
% actor_exit/2 would, or by throwing Reason for a server that is not an
% actor, run as a plain goal. A handler that throws E or fails ends it as
% exception(E) or false, after terminate. Its parent is whoever started
% it, gen_server_start/3,4's caller or a supervisor; a server that traps
% exits ends with its parent's exit, after terminate, as OTP's does.

:- use_module(library(actors)).
:- use_module(library(lists)).

:- meta_predicate(gen_server_start(1, ?, -)).
:- meta_predicate(gen_server_start(1, ?, -, +)).
:- meta_predicate(gen_server(1, ?)).

% A supervisor waits for a gen_server/2 child's init as for gen_server_start/3,4.

:- multifile(actors:'$sync_start'/1).

actors:'$sync_start'(gen_server(_, _)).

% Returns once init has given the first state, with actor_spawn/3's
% options and timeout(T), seconds or infinite, the default; fails if init
% failed, and raises what it threw. One still in init after T seconds is
% killed and its start raises timeout_error(gen_server_start, Pid). An exit
% from a server linked to a caller that traps is taken back either way.

gen_server_start(H, Arg, Pid) :- gen_server_start(H, Arg, Pid, []).

gen_server_start(H, Arg, Pid, Opts) :-
	must_be(list, Opts),
	(	select(timeout(T), Opts, SOpts) -> '$gs_check_timeout'(T, gen_server_start/4)
	;	T = infinite, SOpts = Opts
	),
	actor_spawn(gen_server(H, Arg), Pid, SOpts),
	catch(actors:'$actor_started'(Pid, T), E, '$gs_not_started'(E, Pid)).

'$gs_not_started'(error(actor_error(Pid, false), _), Pid) :- !,
	ignore(actor_recv(exit(Pid, _), [timeout(0)])),
	fail.
'$gs_not_started'(error(timeout_error(actor_call, Pid), _), Pid) :- !,
	actor_unlink(Pid),
	actor_monitor(Pid, Ref),
	actor_exit(Pid, kill),
	actor_recv(down(Ref, Pid, _)),
	ignore(actor_recv(exit(Pid, _), [timeout(0)])),
	throw(error(timeout_error(gen_server_start, Pid), gen_server_start/4)).
'$gs_not_started'(E, Pid) :-
	( actors:'$actor_cancel_ball'(E) -> true ; ignore(actor_recv(exit(Pid, _), [timeout(0)])) ),
	throw(E).

'$gs_check_timeout'(T, Ctx) :-
	(	T == infinite -> true
	;	number(T) -> ( T < 0 -> throw(error(domain_error(not_less_than_zero, T), Ctx)) ; true )
	;	var(T) -> throw(error(instantiation_error, Ctx))
	;	throw(error(type_error(number, T), Ctx))
	).

gen_server_call(Server, Request, Reply) :- actor_call(Server, Request, Reply).

gen_server_call(Server, Request, Reply, Timeout) :- actor_call(Server, Request, Reply, Timeout).

gen_server_cast(Server, Msg) :- actor_send(Server, '$gen_cast'(Msg)).

gen_server_reply(From, Reply) :- actor_reply(From, Reply).

% Stops a server as Reason, after its terminate, and waits for it to end,
% at most Timeout seconds or infinite. One that ends otherwise, as when its
% terminate throws, raises actor_error(Pid, Why).

gen_server_stop(Server) :- gen_server_stop(Server, true, infinite).

gen_server_stop(Server, Reason, Timeout) :-
	actors:'$actor_target'(Server, Id, gen_server_stop/3),
	'$actor_pid'(Id, Pid),
	'$gs_check_timeout'(Timeout, gen_server_stop/3),
	( Timeout == infinite -> Opts = [] ; Opts = [timeout(Timeout)] ),
	actor_monitor(Id, Ref),
	actor_send(Id, '$gen_stop'(Reason)),
	(	actor_recv(down(Ref, _, Why), Opts)
	->	(	Why == noproc -> throw(error(existence_error(actor, Server), gen_server_stop/3))
		;	Why == Reason -> true
		;	Reason == kill, Why == killed -> true
		;	throw(error(actor_error(Pid, Why), gen_server_stop/3))
		)
	;	actor_demonitor(Ref, [flush]),
		throw(error(timeout_error(gen_server_stop, Pid), gen_server_stop/3))
	).

% The server as a goal, for a supervisor's child. Its parent stays unbound
% until a '$started' call names it. T is the idle timeout, which only a
% handler's result sets; the server's own messages keep it.

gen_server(H, Arg) :-
	call(H, init(Arg, S)),
	'$gs_loop'(H, S, _, infinite).

'$gs_loop'(H, S0, Parent, T) :-
	(	T == infinite -> actor_recv(Msg)
	;	actor_recv(Msg, [timeout(T)]) -> true
	;	Msg = timeout
	),
	'$gs_msg'(Msg, H, S0, Parent, T).

'$gs_msg'('$call'(From, '$started'), H, S, Parent, T) :-
	!,
	( var(Parent) -> From = '$from'(Parent, _) ; true ),		% actor_call/4's From
	actor_reply(From, ok),
	'$gs_loop'(H, S, Parent, T).
'$gs_msg'('$gen_stop'(Reason), H, S, _, _) :-
	!,
	'$gs_stop'(H, Reason, S).
'$gs_msg'(exit(P, Reason), H, S, Parent, _) :-
	P == Parent,
	!,
	'$gs_stop'(H, Reason, S).
'$gs_msg'(Msg, H, S0, Parent, _) :-
	'$gs_handle_msg'(Msg, H, S0, Parent).

'$gs_handle_msg'('$call'(From, Request), H, S0, Parent) :-
	!,
	'$gs_handle'(H, call(Request, From, S0, Result), S0),
	'$gs_call_result'(Result, From, H, S0, Parent).
'$gs_handle_msg'('$gen_cast'(Msg), H, S0, Parent) :-
	!,
	'$gs_handle'(H, cast(Msg, S0, Result), S0),
	'$gs_result'(Result, H, S0, Parent).
'$gs_handle_msg'(Msg, H, S0, Parent) :-
	'$gs_handle'(H, info(Msg, S0, Result), S0),
	'$gs_result'(Result, H, S0, Parent).

% A handler that throws or fails gets its terminate first, but not when the
% server is being killed, which lands as a cancel.

'$gs_handle'(H, Goal, S0) :-
	(	catch(call(H, Goal), E, '$gs_crash'(H, E, S0))
	->	true
	;	ignore(call(H, terminate(false, S0))),
		fail
	).

'$gs_crash'(H, E, S0) :-
	(	E \= unwind(_), \+ actors:'$actor_cancel_ball'(E)
	->	ignore(call(H, terminate(exception(E), S0)))
	;	true
	),
	throw(E).

% A call's reply goes before the server goes on or stops. A clause that loops
% cuts first: a test before its cut leaves the clause a frame of its own.

'$gs_call_result'(Result, _, H, S0, P) :- var(Result), !, '$gs_result'(Result, H, S0, P).
'$gs_call_result'(reply(Reply, S), From, H, _, P) :- !, actor_reply(From, Reply), '$gs_loop'(H, S, P, infinite).
'$gs_call_result'(reply(Reply, S, T), From, H, S0, P) :-
	!,
	(	'$gs_idle'(T)
	->	actor_reply(From, Reply),
		'$gs_loop'(H, S, P, T)
	;	'$gs_result'(reply(Reply, S, T), H, S0, P)
	).
'$gs_call_result'(stop(Reason, Reply, S), From, H, _, _) :- !, actor_reply(From, Reply), '$gs_stop'(H, Reason, S).
'$gs_call_result'(Result, _, H, S0, P) :- '$gs_result'(Result, H, S0, P).

'$gs_result'(Result, H, S0, _) :- var(Result), !, '$gs_bad'(instantiation_error, H, S0).
'$gs_result'(noreply(S), H, _, P) :- !, '$gs_loop'(H, S, P, infinite).
'$gs_result'(noreply(S, T), H, S0, P) :-
	!,
	(	'$gs_idle'(T)
	->	'$gs_loop'(H, S, P, T)
	;	'$gs_bad'(domain_error(gen_server_result, noreply(S, T)), H, S0)
	).
'$gs_result'(stop(Reason, S), H, _, _) :- !, '$gs_stop'(H, Reason, S).
'$gs_result'(Result, H, S0, _) :- '$gs_bad'(domain_error(gen_server_result, Result), H, S0).

'$gs_idle'(T) :- ( T == infinite -> true ; number(T), T >= 0 ).

'$gs_bad'(Formal, H, S0) :-
	E = error(Formal, gen_server/2),
	ignore(call(H, terminate(exception(E), S0))),
	throw(E).

% Any reason but true ends the server as an exit signal to itself would, so
% it stops trapping first, or throws it from a plain goal, which no signal
% can end.

'$gs_stop'(H, Reason, S) :-
	ignore(call(H, terminate(Reason, S))),
	task_self(Me),
	(	Reason == true
	->	true
	;	\+ actors:'$actor_kind'(Me, _)
	->	throw(Reason)
	;	actor_flag(trap_exit, false),
		actor_exit(Me, Reason),
		actor_recv('$gen_never')
	).

:- help(gen_server_start(+callable,+term,-integer), [iso(false)]).
:- help(gen_server_start(+callable,+term,-integer,+list), [iso(false)]).
:- help(gen_server_call(+integer,+term,?term), [iso(false)]).
:- help(gen_server_call(+integer,+term,?term,+number), [iso(false)]).
:- help(gen_server_cast(+integer,+term), [iso(false)]).
:- help(gen_server_reply(+term,+term), [iso(false)]).
:- help(gen_server_stop(+integer), [iso(false)]).
:- help(gen_server_stop(+integer,+term,+number), [iso(false)]).
:- help(gen_server(+callable,+term), [iso(false)]).
