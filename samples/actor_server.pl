% A server behaviour over library(actors), as Erlang's gen_server: a loop that keeps a state and hands each message to
% a handler, which answers calls, takes casts and other messages, and may stop the server.
%
%	tpl samples/actor_server.pl -g main,halt
%
% A handler is a closure, called with one more argument as
%
%	init(Arg, S)                       the first state, from server_start/3,4's Arg
%	call(Request, From, S0, Result)    a server_call/3,4; Result is reply(Reply, S), noreply(S),
%	                                   stop(Reason, Reply, S) or stop(Reason, S)
%	cast(Msg, S0, Result)              a server_cast/2; Result is noreply(S) or stop(Reason, S)
%	info(Msg, S0, Result)              any other message, as from actor_send/2, a timer or a monitor; as for a cast
%	terminate(Reason, S)               last, when a handler stops the server, throws or fails; it may fail
%
% noreply(S) for a call leaves the caller waiting for a server_reply(From, Reply), which the handler can make later,
% while taking another message, as wait/1 below does. A server stopped with Reason true ends normally, and with any
% other reason ends as actor_exit/2 would end it. One whose handler throws E or fails ends as exception(E) or false,
% and a caller waiting on it gets actor_error(Pid, Reason). The state is the loop's argument, so nothing is updated in
% place. A server killed from outside, as a supervisor's children are when it stops, ends without terminate.
%
% server(Handler, Arg) is the server as a goal, for a supervisor's child; server_start/3,4 spawns it with
% actor_spawn/3's options, such as name(N) or thread(true). This is a sample rather than a library, as
% docs/DESIGN-GUSTTO-missing.md suggests for item 10.

:- use_module(library(actors)).
:- use_module(library(lists)).

server_start(Handler, Arg, Pid) :- server_start(Handler, Arg, Pid, []).
server_start(Handler, Arg, Pid, Opts) :- actor_spawn(server(Handler, Arg), Pid, Opts).

server_call(Server, Request, Reply) :- actor_call(Server, Request, Reply).
server_call(Server, Request, Reply, Timeout) :- actor_call(Server, Request, Reply, Timeout).
server_cast(Server, Msg) :- actor_send(Server, '$cast'(Msg)).
server_reply(From, Reply) :- actor_reply(From, Reply).

server(H, Arg) :-
	call(H, init(Arg, S)),
	server_loop(H, S).

server_loop(H, S0) :-
	actor_recv(Msg),
	(	Msg = '$call'(From, Request)
	->	handle(H, call(Request, From, S0, Result), S0),
		call_result(Result, From, H, S0)
	;	Msg = '$cast'(Cast)
	->	handle(H, cast(Cast, S0, Result), S0),
		result(Result, H, S0)
	;	handle(H, info(Msg, S0, Result), S0),
		result(Result, H, S0)
	).

% A handler that throws or fails gets its terminate first.

handle(H, Goal, S0) :-
	(	catch(call(H, Goal), E, (ignore(call(H, terminate(exception(E), S0))), throw(E)))
	->	true
	;	ignore(call(H, terminate(false, S0))),
		fail
	).

% A call's reply goes before the server goes on or stops.

call_result(reply(Reply, S), From, H, _) :- !, actor_reply(From, Reply), server_loop(H, S).
call_result(stop(Reason, Reply, S), From, H, _) :- !, actor_reply(From, Reply), stop(H, Reason, S).
call_result(Result, _, H, S0) :- result(Result, H, S0).

result(noreply(S), H, _) :- !, server_loop(H, S).
result(stop(Reason, S), H, _) :- !, stop(H, Reason, S).
result(Result, H, S0) :-
	E = error(domain_error(server_result, Result), server_loop/2),
	ignore(call(H, terminate(exception(E), S0))),
	throw(E).

% Any reason but true ends the server as an exit signal to itself would, so it has to stop trapping first.

stop(H, Reason, S) :-
	ignore(call(H, terminate(Reason, S))),
	(	Reason == true
	->	true
	;	actor_flag(trap_exit, false),
		actor_self(Me),
		actor_exit(Me, Reason),
		actor_recv('$never')
	).

% The example handler: a key-value store. A get/1 of a missing key answers none, and wait/1 holds its caller until the
% key is put. put/3 also takes the key out after some seconds, unless it has been put again, by a timer whose message
% comes back as info. crash throws.

kv(init(Pairs, kv(Pairs, []))).
kv(call(get(K), _, S, reply(V, S))) :- S = kv(Ps, _), ( memberchk(K-V0, Ps) -> V = V0 ; V = none ).
kv(call(put(K, V), _, kv(Ps0, Ws0), reply(ok, kv([K-V|Ps], Ws)))) :- del(K, Ps0, Ps), wake(Ws0, K, V, Ws).
kv(call(put(K, V, Secs), From, S0, Result)) :-
	actor_self(Me),
	actor_send_after(Secs, Me, expire(K, V), _),
	kv(call(put(K, V), From, S0, Result)).
kv(call(wait(K), From, S, Result)) :-
	S = kv(Ps, Ws),
	( memberchk(K-V, Ps) -> Result = reply(V, S) ; Result = noreply(kv(Ps, [K-From|Ws])) ).
kv(call(crash, _, _, _)) :- throw(crashed).
kv(call(stop, _, S, stop(true, ok, S))).
kv(cast(delete(K), kv(Ps0, Ws), noreply(kv(Ps, Ws)))) :- del(K, Ps0, Ps).
kv(info(expire(K, V), kv(Ps0, Ws), noreply(kv(Ps, Ws)))) :- !, ( selectchk(K-V, Ps0, Ps1) -> Ps = Ps1 ; Ps = Ps0 ).
kv(info(Msg, S, noreply(S))) :- format("  kv: unexpected ~q~n", [Msg]).
kv(terminate(Reason, kv(Ps, _))) :- format("  kv: terminate(~q) holding ~q~n", [Reason, Ps]).

del(K, Ps0, Ps) :- ( selectchk(K-_, Ps0, Ps1) -> Ps = Ps1 ; Ps = Ps0 ).

wake([], _, _, []).
wake([K0-From|Ws0], K, V, Ws) :-
	( K0 == K -> server_reply(From, V), Ws = Ws1 ; Ws = [K0-From|Ws1] ),
	wake(Ws0, K, V, Ws1).

% The tour. Everything here is a task on the main thread, so the server and the clients run while main waits in a
% receive: in a call, or in pause/1, a receive that nothing answers.

main :-
	server_start(kv, [a-1], P),
	server_call(P, get(a), A), show(get(a), A),
	server_cast(P, delete(a)),
	server_call(P, get(a), A2), show('get(a) after delete(a)', A2),
	actor_spawn(server_call(P, put(color, red), _), _),	% runs when main next waits, after wait(color) is sent
	server_call(P, wait(color), C), show(wait(color), C),
	server_call(P, put(temp, 21, 0.05), _),
	server_call(P, get(temp), T1), show(get(temp), T1),
	pause(0.1),
	server_call(P, get(temp), T2), show('get(temp) 0.1 s later', T2),
	actor_send(P, hello),
	server_call(P, stop, R), show(stop, R),
	supervisor_start([child(server(kv, []), [name(kv)])], Sup),
	await_name(kv, none, K1),
	server_call(kv, put(x, 1), _),
	catch(server_call(kv, crash, _), error(actor_error(_, Why), _), true), show(crash, Why),
	await_name(kv, K1, K2),
	server_call(kv, get(x), X), show('get(x) from the restarted kv', X),
	actor_monitor(K2, Ref),
	supervisor_stop(Sup),
	actor_recv(down(Ref, K2, Down)), show('kv after supervisor_stop/1', Down).

show(What, Got) :- format("~w: ~q~n", [What, Got]).

pause(Secs) :- \+ actor_recv('$pause', [timeout(Secs)]).

await_name(Name, Old, Pid) :- actor_whereis(Name, Pid), Pid \== Old, !.
await_name(Name, Old, Pid) :- pause(0.01), await_name(Name, Old, Pid).
