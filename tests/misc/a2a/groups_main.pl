% Node A of tests/misc/a2a_groups.sh, at ws://127.0.0.1:3700/node, with gateways on 3701 (group(workers)) and 3702
% (goal(route), sending "Group Text" to Group), both member_timeout(2); peers B, C and D (a2a/groups_peer.pl) as that
% file says. Members are on A, on B, and on C and D, which a gateway mustn't call. Gateways from groups in
% docs/a2a-bridge.md.

:- use_module(library(a2a)).
:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).
:- consult(groups_members).

:- dynamic(up/1).
:- dynamic(got/2).

a('ws://127.0.0.1:3700/node').
b('ws://127.0.0.1:3705/node').
c('ws://127.0.0.1:3706/node').
d('ws://127.0.0.1:3707/node').

ready(Port) :- assertz(up(Port)).

until(G) :- until(G, 200).
until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.05), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

say(L, X) :- format("~w: ~w~n", [L, X]).

u(Port, U) :- format(atom(U), "http://127.0.0.1:~d", [Port]).

% The task's state and its message's text.

line(task(_, _, State, Info), L) :-
	!,
	(memberchk(message(Ps), Info), findall(T, member(text(T), Ps), Ts), Ts = [T0|_] -> true ; T0 = ""),
	format(chars(L), "~w ~s", [State, T0]).
line(R, L) :- format(chars(L), "~q", [R]).

ask(Port, Text, L) :-
	u(Port, U),
	catch((a2a_send(U, Text, R, []), line(R, L)), E, format(chars(L), "~q", [E])).

show(Label, Port, Text) :- ask(Port, Text, L), format("~w: ~s~n", [Label, L]).

% Asks on a thread of its own, the line kept as got(Key, Line).

ask_apart(Key, Port, Text, T) :- thread_create((ask(Port, Text, L), assertz(got(Key, L))), T, []).

said(Key, Label) :- (got(Key, L) -> format("~w: ~s~n", [Label, L]) ; say(Label, none)).

route([text(T)|_]) :-
	append(G0, [' '|Rest], T),
	atom_chars(G, G0),
	a2a_forward(G, [text(Rest)]).

% Members on A, each a thread actor, as the main thread runs the tests.

local(Group, Name, Mode, P) :-
	actor_spawn(worker(Name, Mode), P, [thread(true)]),
	pg_join(Group, P, []).

remote(Node, Group, Name, Mode) :-
	actor_send('@'(ctl, Node), join(Group, Name, Mode)),
	(actor_recv(joined(Name), [timeout(5)]) -> true ; say(not_joined, Name)).

members(Group, N) :- pg_members(Group, Ms), length(Ms, N).

etag(Port, E) :-
	u(Port, U0),
	atom_concat(U0, '/.well-known/agent-card.json', U),
	http_get(U, _, [status_code(_), header(etag, E)]).

main(BPid) :-
	errors,
	catch(a2a_forward(workers, "x", _, []), error(E, _), true),
	say(before_node, E),
	a(A), b(B), c(C), d(D),
	node_start([port(3700), name(A), tick(2),
		peers([peer(B, k1, trusted), peer(C, k2, restricted([names(['$pg', test])])), peer(D, k3, trusted)])]),
	actor_self(Me),
	actor_register(test, Me),
	forall(member(N, [B, C, D]), until(catch(node_connect(N), _, fail))),
	thread_create(a2a_serve(http(3701), group(workers), [member_timeout(2), started(ready)]), T1, []),
	thread_create(a2a_serve(http(3702), goal(route), [member_timeout(2), started(ready)]), T2, []),
	until(up(3701)),
	until(up(3702)),
	show(no_members, 3701, "hi"),
	etag(3701, E0),
	local(workers, a1, ok, _),
	show(local, 3701, "hello"),
	ask(3701, "info", IL),
	(	u(3701, U1), a2a_send(U1, "info", task(Id, Ctx, _, Info), []), memberchk(message([text(IT)|_]), Info),
		format(chars(Want), "[task(~q),context(~q),caller(local)]", [Id, Ctx]), IT == Want
	->	say(info_names_task, yes)
	;	say(info_names_task, IL)
	),
	show(reject, 3701, "reject"),
	show(error, 3701, "oops"),
	show(bad_answer, 3701, "foo"),
	remote(B, remote, b1, ok),
	until(members(remote, 1)),
	show(remote, 3702, "remote hi"),
	local(busyone, x1, busy, _),
	local(busyone, a2, ok, _),
	all_same(busy_then_idle, "busyone x", "completed a2: x"),
	local(allbusy, x2, busy, _),
	local(allbusy, x3, busy, _),
	show(all_busy, 3702, "allbusy x"),
	local(pair, p1, ok, _),
	local(pair, p2, ok, _),
	findall(L, (between(1, 20, _), ask(3702, "pair x", L)), Ls),
	(memberchk("completed p1: x", Ls), memberchk("completed p2: x", Ls) -> say(both_used, yes) ; say(both_used, Ls)),
	local(gone, g1, ok, G1),
	pg_leave(gone, G1),
	until(members(gone, 0)),
	timed(no_member, 3702, "gone x", 0, 1.9),
	local(crash, k1, crash, _),
	show(crash, 3702, "crash x"),
	no_retry,
	local(silent, s1, silent, _),
	timed(timeout, 3702, "silent x", 1.9, 4),
	leave_during_call,
	cancel,
	remote(C, restricted, c1, ok),
	until(members(restricted, 1)),
	say(restricted_listed, yes),
	timed(restricted_member, 3702, "restricted x", 0, 1.9),
	remote(D, drestricts, d1, ok),
	until(members(drestricts, 1)),
	timed(member_restricts_us, 3702, "drestricts x", 0, 1.9),
	remote(D, dandb, d2, ok),
	remote(B, dandb, b2, ok),
	until(members(dandb, 2)),
	all_same(skips_refusal, "dandb x", "completed b2: x"),
	too_big(B),
	(catch(a2a_forward(workers, "info", FA, []), E, FA = E) -> say(forward_outside, FA) ; say(forward_outside, failed)),
	etag(3701, E1),
	(E0 == E1 -> say(card_unchanged, yes) ; say(card_unchanged, no)),
	remote(B, bdies, b3, signal),
	until(members(bdies, 1)),
	ask_apart(bdies, 3702, "bdies x", TB),
	(actor_recv(called(b3), [timeout(10)]) -> true ; say(not_called, b3)),
	format(atom(Kill), "kill -9 ~w", [BPid]),
	shell(Kill),
	thread_join(TB, _),
	said(bdies, node_down),
	until(members(bdies, 0)),
	say(dropped_on_nodedown, yes),
	forall(member(P, [3701, 3702]), (http_stop_server(P, []), etag(P, _) -> true ; true)),
	thread_join(T1, _),
	thread_join(T2, _),
	halt.

% Ten tasks, each of which must give Want: the random start lands on the member that passes the call on in some.

all_same(Label, Text, Want) :-
	findall(L, (between(1, 10, _), ask(3702, Text, L)), Ls),
	(forall(member(L, Ls), L == Want) -> format("~w: ~s, 10 times~n", [Label, Want]) ; say(Label, Ls)).

% A member that crashes isn't retried: a call that started at the crasher ends there, whatever the other would answer.
% Twenty groups, so some start at the crasher.

no_retry :-
	findall(R, (between(1, 20, I), no_retry(I, R)), Rs),
	(	forall(member(R, Rs), memberchk(R, [ok, started_at_count])), memberchk(ok, Rs) -> say(no_retry, yes)
	;	say(no_retry, Rs)
	).

no_retry(I, R) :-
	format(atom(G), "mixed~d", [I]),
	format(atom(K), "crash~d", [I]),
	format(atom(M), "count~d", [I]),
	local(G, K, crash, _),
	local(G, M, count, _),
	format(chars(T), "~a x", [G]),
	ask(3702, T, L),
	findall(x, called(M), Cs),
	length(Cs, NC),
	format(chars(Done), "completed ~a: x", [M]),
	(	called(K) -> (L == "failed The member ended before it answered", NC =:= 0 -> R = ok ; R = L-NC)
	;	L == Done, NC =:= 1 -> R = started_at_count
	;	R = L-NC
	).

% A message larger than B takes goes to A's member, and with B's alone the task is too large for any.

too_big(B) :-
	length(Xs, 3000),
	maplist(=(x), Xs),
	append("big ", Xs, T1),
	remote(B, big, b4, ok),
	local(big, a5, ok, _),
	until(members(big, 2)),
	findall(L, (between(1, 10, _), ask(3702, T1, L)), Ls),
	(forall(member(L, Ls), append("completed a5: x", _, L)) -> say(too_big_passed_on, yes) ; say(too_big_passed_on, no)),
	append("bigonly ", Xs, T2),
	remote(B, bigonly, b5, ok),
	until(members(bigonly, 1)),
	show(too_big, 3702, T2),
	show(small_enough, 3702, "bigonly x").

% A task's line, and whether it took from Min to Max seconds.

timed(Label, Port, Text, Min, Max) :-
	get_time(T0),
	ask(Port, Text, L),
	get_time(T1),
	S is T1 - T0,
	(S >= Min, S < Max -> In = in_time ; In = took(S)),
	format("~w: ~s, ~w~n", [Label, L, In]).

errors :-
	X = f(X),
	forall(
		member(G, [a2a_serve(http(3709), group(_), []), a2a_serve(http(3709), group(g(_)), []),
			a2a_serve(http(3709), goal(route), [member_timeout(-1)]), a2a_serve(http(3709), goal(route), [member_timeout(x)]),
			a2a_forward(g, "x"), a2a_forward(g, "x", _, [timeout(0)]), a2a_forward(g, "x", _, [nope]),
			a2a_forward(g, foo(1), _, []), a2a_forward(g, "x", _, [timeout(_)]), a2a_forward(X, "x", _, [])]),
		(catch(G, error(E, _), true), (E = type_error(T, _) -> say(error, type_error(T)) ; say(error, E)))).

% A member leaving during a call still answers it, and the group's next task goes to another.

leave_during_call :-
	local(leave, h1, hold, H1),
	ask_apart(leave, 3702, "leave x", T),
	until(actor_whereis(holder, _)),
	pg_leave(leave, H1),
	local(leave, l2, ok, _),
	until(members(leave, 1)),
	actor_send(holder, release),
	thread_join(T, _),
	said(leave, left_during_call),
	until(\+ actor_whereis(holder, _)),
	show(after_leave, 3702, "leave y").

% CancelTask ends the task; the member sees its caller killed, and takes the next task.

cancel :-
	local(hold, h2, hold, _),
	u(3702, U),
	a2a_send(U, "hold x", task(Id, _, S0, _), [return_immediately(true)]),
	until(actor_whereis(holder, _)),
	a2a_cancel(U, Id, task(_, _, S1, _)),
	(actor_recv(holder_down(Why), [timeout(5)]) -> true ; Why = none),
	say(cancel, S0-S1-Why),
	show(after_cancel, 3702, "hold quick").
