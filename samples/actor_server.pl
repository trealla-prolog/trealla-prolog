% A key-value store as a library(gen_server) server, and a tour of it: calls, casts, a call answered later, a timer's
% message as info, stopping, and a supervisor restarting the store after a crash and stopping it gracefully.
%
%	tpl samples/actor_server.pl -g main,halt
%
% The handler is a closure, called with one more argument as
%
%	init(Arg, S)                       the first state, from gen_server_start/3,4's Arg
%	call(Request, From, S0, Result)    a gen_server_call/3,4; Result is reply(Reply, S), noreply(S),
%	                                   stop(Reason, Reply, S) or stop(Reason, S)
%	cast(Msg, S0, Result)              a gen_server_cast/2; Result is noreply(S) or stop(Reason, S)
%	info(Msg, S0, Result)              any other message, as from actor_send/2, a timer or a monitor; as for a cast
%	terminate(Reason, S)               last, when the server stops, unless it is killed; it may fail
%
% noreply(S) for a call leaves the caller waiting for a gen_server_reply(From, Reply), which the handler can make
% later, while taking another message, as wait/1 below does. The state is the loop's argument, so nothing is updated in
% place.

:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(lists)).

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
	( K0 == K -> gen_server_reply(From, V), Ws = Ws1 ; Ws = [K0-From|Ws1] ),
	wake(Ws0, K, V, Ws1).

% The tour. Everything here is a task on the main thread, so the server and the clients run while main waits in a
% receive: in a call, or in pause/1, a receive that nothing answers. Under the supervisor the store traps exits, so the
% supervisor's shutdown, with a second's grace, reaches its terminate.

main :-
	gen_server_start(kv, [a-1], P),
	gen_server_call(P, get(a), A), show(get(a), A),
	gen_server_cast(P, delete(a)),
	gen_server_call(P, get(a), A2), show('get(a) after delete(a)', A2),
	actor_spawn(gen_server_call(P, put(color, red), _), _),	% runs when main next waits, after wait(color) is sent
	gen_server_call(P, wait(color), C), show(wait(color), C),
	gen_server_call(P, put(temp, 21, 0.05), _),
	gen_server_call(P, get(temp), T1), show(get(temp), T1),
	pause(0.1),
	gen_server_call(P, get(temp), T2), show('get(temp) 0.1 s later', T2),
	actor_send(P, hello),
	gen_server_call(P, stop, R), show(stop, R),
	supervisor_start([child(gen_server(kv, []), [name(kv), trap_exit(true), shutdown(1)])], Sup),
	gen_server_call(kv, put(x, 1), _),
	catch(gen_server_call(kv, crash, _), error(actor_error(_, Why), _), true), show(crash, Why),
	supervisor_children(Sup, [K-_]),				% answered once kv has restarted
	gen_server_call(kv, get(x), X), show('get(x) from the restarted kv', X),
	gen_server_call(kv, put(y, 2), _),
	actor_monitor(K, Ref),
	supervisor_stop(Sup),
	actor_recv(down(Ref, K, Down)), show('kv after supervisor_stop/1', Down).

show(What, Got) :- format("~w: ~q~n", [What, Got]).

pause(Secs) :- \+ actor_recv('$pause', [timeout(Secs)]).
