% Driver for tests/misc/a2a_limits.sh: library(a2a)'s max_tasks(N), max_spawned(N) and keep(N, Secs) count for each
% caller of tokens(...) alone. Servers on 3411 (a goal agent, max_tasks(2), keep(2, 600) and push to loopback), 3413 (a
% model, keep(1, 600)) and 3415 (a goal agent, max_spawned(2)), each with two tokens for caller a and one for b; a webhook
% on 3412 that answers once released(hook) is, and a model on 3414 that says how many messages it was sent.

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(sockets)).
:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).
:- consult(agents).

:- dynamic(up/1).
:- dynamic(posted/0).

ready(Port) :- assertz(up(Port)).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

hook(R) :-
	memberchk(method(M), R),
	(	M == post -> http_read_data(R, _, [to(chars)]), assertz(posted), http_spawn(hook_reply, [])
	;	hook_reply
	).

hook_reply :- hold(hook), format("Content-type: text/plain~n~nok~n").

model(R) :-
	memberchk(method(M), R),
	(	M == post ->
		http_read_data(R, Body, [to(chars)]),
		once(phrase(json_chars(pairs(Ps)), Body)),
		memberchk(string("messages")-list(Ms), Ps),
		length(Ms, N),
		format("Content-type: application/json~n~n{\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"saw ~d\"}}]}", [N])
	;	format("Content-type: text/plain~n~nok~n")
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The client: Token names the caller, and a reply is its result, error(Code) or http(Status)

rpc(Port, Token, Method, Params, R) :-
	format(atom(U), "http://127.0.0.1:~d/a2a", [Port]),
	format(atom(Auth), "Bearer ~w", [Token]),
	format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"~s\",\"params\":~s}", [Method, Params]),
	http_get(U, Reply, [status_code(Code), post(string('application/json', Body)), request_header('A2A-Version'='1.0'),
		request_header('Authorization'=Auth)]),
	(	Code \== 200 -> R = http(Code)
	;	once(phrase(json_chars(pairs(Ps)), Reply)),
		(	memberchk(string("result")-R0, Ps) -> R = R0
		;	memberchk(string("error")-pairs(E), Ps), memberchk(string("code")-number(C), E), R = error(C)
		)
	).

% Opts holding now, not to wait for the task, hook, to have it pushed to the webhook, and context(Ctx).

send(Port, Token, Text, Opts, R) :-
	(memberchk(now, Opts) -> N = "\"returnImmediately\":true" ; N = "\"returnImmediately\":false"),
	(memberchk(hook, Opts) -> P = ",\"taskPushNotificationConfig\":{\"url\":\"http://127.0.0.1:3412/h\"}" ; P = []),
	(memberchk(context(Ctx), Opts) -> format(chars(C), ",\"contextId\":\"~s\"", [Ctx]) ; C = []),
	format(chars(Ps), "{\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_USER\",\"parts\":[{\"text\":\"~s\"}]~s},\"configuration\":{~s~s}}",
		[Text, C, N, P]),
	rpc(Port, Token, "SendMessage", Ps, R0),
	(	R0 = pairs([string("task")-pairs(T)|_]) ->
		memberchk(string("id")-string(Id), T),
		memberchk(string("contextId")-string(Cx), T),
		memberchk(string("status")-pairs(St), T),
		(memberchk(string("message")-pairs(M), St), memberchk(string("parts")-list([pairs(Pt)|_]), M),
			memberchk(string("text")-string(X), Pt) -> true ; X = "-"),
		R = task(Id, Cx, X)
	;	R = R0
	).

state(Port, Token, Id, S) :-
	format(chars(Ps), "{\"id\":\"~s\"}", [Id]),
	rpc(Port, Token, "GetTask", Ps, R),
	(	R = pairs(T) -> memberchk(string("status")-pairs(St), T), memberchk(string("state")-string(Cs), St), atom_chars(S, Cs)
	;	S = R
	).

listed(Port, Token, N) :-
	rpc(Port, Token, "ListTasks", "{}", pairs(Ps)),
	memberchk(string("totalSize")-number(N), Ps).

show(Label, R) :-
	(R = task(_, _, X) -> format("~w: task, ~s~n", [Label, X]) ; format("~w: ~w~n", [Label, R])).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	Tokens = tokens(['tok-a'-a, 'tok-a2'-a, 'tok-b'-b]),
	thread_create(a2a_serve(http(3411), goal(agent), [Tokens, max_tasks(2), keep(2, 600),
		push([addresses([loopback]), timeout(20), retries(0)]), started(ready)]), T1, []),
	thread_create(http_server(hook, [port('127.0.0.1':3412), started(ready)]), T2, []),
	thread_create(a2a_serve(http(3413), tools([base_url('http://127.0.0.1:3414/v1')], []), [Tokens, keep(1, 600),
		started(ready)]), T3, []),
	thread_create(http_server(model, [port('127.0.0.1':3414), started(ready)]), T4, []),
	thread_create(a2a_serve(http(3415), goal(agent), [Tokens, max_spawned(2), started(ready)]), T5, []),
	Ps = [3411, 3412, 3413, 3414, 3415],
	forall(member(P, Ps), until(up(P), 200)),
	maplist(phase, [running, finished, senders, contexts, requests]),
	forall(member(P, Ps), http_stop_server(P, [])),
	forall(member(P, Ps), (format(atom(U), "http://127.0.0.1:~d/", [P]), catch(http_get(U, _, [status_code(_)]), _, true))),
	maplist(thread_join, [T1, T2, T3, T4, T5], Ss),
	format("stopped: ~w~n", [Ss]).

phase(G) :-
	(	catch(G, E, (format("~w raised ~q~n", [G, E]), fail)) -> true
	;	format("~w failed~n", [G])
	).

running :-
	send(3411, 'tok-a', "hold k", [now], A1), show(a_first, A1),
	send(3411, 'tok-a', "hold k", [now], A2), show(a_second, A2),
	send(3411, 'tok-a', "echo a", [], A3), show(a_third, A3),
	send(3411, 'tok-a2', "echo a", [], A4), show(a_by_another_token, A4),
	send(3411, 'tok-b', "hold k", [now], B1), show(b_first, B1),
	send(3411, 'tok-b', "echo b", [], B2), show(b_second, B2),
	assertz(released(k)),
	A1 = task(Id1, _, _), A2 = task(Id2, _, _),
	until((state(3411, 'tok-a', Id1, 'TASK_STATE_COMPLETED'), state(3411, 'tok-a', Id2, 'TASK_STATE_COMPLETED')), 200),
	send(3411, 'tok-a', "echo a", [], A5), show(a_once_released, A5).

finished :-
	send(3411, 'tok-a', "echo kept", [], A), A = task(Id, _, _),
	findall(B, (member(_, [1, 2, 3]), send(3411, 'tok-b', "echo b", [], task(B, _, _))), [B1, B2, B3]),
	state(3411, 'tok-a', Id, S), format("a's task after three of b's: ~w~n", [S]),
	findall(Sb, (member(B, [B1, B2, B3]), state(3411, 'tok-b', B, Sb)), Sbs), format("b's three: ~w~n", [Sbs]),
	listed(3411, 'tok-a', Na), listed(3411, 'tok-b', Nb), format("kept: ~d of a's, ~d of b's~n", [Na, Nb]).

% A task ended whose sender still runs is kept beside those counted, and dropped as the oldest of its caller's once it
% ends.

senders :-
	send(3411, 'tok-a', "echo 1", [hook], A1), show(a_first_pushed, A1),
	send(3411, 'tok-a', "echo 2", [hook], A2), show(a_second_pushed, A2),
	send(3411, 'tok-a', "echo 3", [hook], A3), show(a_third_pushed, A3),
	send(3411, 'tok-b', "echo 4", [hook], B1), show(b_first_pushed, B1),
	until((findall(x, posted, Xs), length(Xs, 3)), 200),
	findall(I, (member(_, [1, 2]), send(3411, 'tok-a', "echo a", [], task(I, _, _))), Is),
	listed(3411, 'tok-a', Na), format("a's while its senders run: ~d~n", [Na]),
	assertz(released(hook)),
	until(listed(3411, 'tok-a', 2), 400),
	findall(S, (member(I, Is), state(3411, 'tok-a', I, S)), Ss), format("a's once they end: ~w~n", [Ss]),
	B1 = task(Ib, _, _), state(3411, 'tok-b', Ib, Sb), format("b's: ~w~n", [Sb]).

contexts :-
	send(3413, 'tok-a', "one", [], A1), show(a_opens, A1), A1 = task(_, Ctx, _),
	send(3413, 'tok-b', "one", [], B1), show(b_opens, B1),
	send(3413, 'tok-b', "one", [context(Ctx)], B2), show(b_in_a_context_of_that_name, B2),
	send(3413, 'tok-a', "two", [context(Ctx)], A2), show(a_goes_on, A2),
	send(3413, 'tok-a', "one", [], A3), show(a_opens_another, A3),
	send(3413, 'tok-a', "three", [context(Ctx)], A4), show(a_back_in_the_first, A4).

% Requests served at once: a caller with max_spawned(2) of them waiting is refused, and those with no valid token, here
% two that send the body they promise a byte at a time, have a count of their own. A request is counted till its thread is done,
% so each waits for the counts it needs.

requests :-
	findall(T, (member(_, [1, 2]), thread_create(send(3415, 'tok-a', "hold r", [], _), T, [])), Ts),
	spawned(ok(a), 2),
	send(3415, 'tok-a', "echo a", [], A1), show(a_with_two_waiting, A1),
	send(3415, 'tok-a2', "echo a", [], A2), show(a_by_another_token_with_two_waiting, A2),
	send(3415, 'tok-b', "echo b", [], B1), show(b_meanwhile, B1),
	thread_create(strangers, Tn, []),
	spawned(none, 2),
	send(3415, 'tok-c', "echo c", [], C1), show(no_valid_token_with_two_waiting, C1),
	spawned(ok(b), 0),
	send(3415, 'tok-b', "echo b", [], B2), show(b_beside_them, B2),
	assertz(released(strangers)),
	thread_join(Tn, _),
	spawned(none, 0),
	send(3415, 'tok-c', "echo c", [], C2), show(no_valid_token, C2),
	assertz(released(r)),
	maplist(thread_join, Ts, _),
	spawned(ok(a), 0),
	send(3415, 'tok-a', "echo a", [], A3), show(a_once_they_end, A3).

strangers :-
	stranger(S1),
	stranger(S2),
	trickle([S1, S2]),
	forall(member(S, [S1, S2]), catch(close(S), _, true)).

trickle(Ss) :-
	(	released(strangers) -> true
	;	forall(member(S, Ss), catch((write(S, x), flush_output(S)), _, true)),
		sleep(0.1),
		trickle(Ss)
	).

stranger(S) :-
	socket_client_open('127.0.0.1':3415, S, []),
	format(S, "POST /a2a HTTP/1.1\r\nHost: x\r\nContent-Length: 100000\r\n\r\n", []),
	flush_output(S).

spawned(Pool, N) :- until((findall(x, thread_httpd:'$http_spawned'(3415, _, Pool), Xs), length(Xs, N)), 400).
