% Driver for tests/misc/a2a_http.sh: library(a2a)'s JSON-RPC server on port 3449 (loopback, a goal agent, with
% keep_alive(1)), 3450 (the same behind two callers' tokens, with max_tasks(1), max_body(1000) and ask_timeout(1)) and
% 3451 (a model with tools, the model a script served on 3452, and keep(4, 3600)), asked by http_client, and streams
% read through http_open/3.

:- use_module(library(a2a)).
:- use_module(library(actors)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(sockets)).
:- use_module(library(http/http_client)).
:- use_module(library(http/http_open)).
:- use_module(library(http/thread_httpd)).
:- consult(agents).

:- dynamic(up/1).
:- dynamic(script/1).
:- dynamic(seen/1).
:- dynamic(stalled/0).
:- dynamic(stall_done/0).
:- dynamic(streamed/3).
:- dynamic(first_task/2).

ready(Port) :- assertz(up(Port)).

wait_up(Port) :- until(up(Port), 200).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% A scripted model, as in llm_tools.pl: each request is answered with the next script/1, and the roles of its
% messages are kept. A stall waits on a thread of its own, so the server goes on, till released(stall), then ends
% without a reply, its client having been cancelled.

model(R) :-
	memberchk(path(P), R),
	(	P == "/stop" -> format("Content-type: text/plain~n~nbye~n")
	;	model_answer(R)
	).

model_answer(R) :-
	http_read_data(R, Body, [to(chars)]),
	once(phrase(json_chars(pairs(Ps)), Body)),
	memberchk(string("messages")-list(Ms), Ps),
	findall(Role, (member(pairs(M), Ms), memberchk(string("role")-string(Rs), M), atom_chars(Role, Rs)), Roles),
	assertz(seen(Roles)),
	(retract(script(S)) -> true ; S = text("no script left")),
	(S == stall -> assertz(stalled), http_spawn(stall, []) ; true),
	model_reply(S, Reply),
	once(phrase(json_chars(Reply), Js)),
	format("Content-type: application/json~n~n~s", [Js]).

model_reply(text(T), J) :- choice(pairs([string("role")-string("assistant"), string("content")-string(T)]), J).
model_reply(call(Id, Name, Args), J) :-
	F = string("function")-pairs([string("name")-string(Name), string("arguments")-string(Args)]),
	C = pairs([string("id")-string(Id), string("type")-string("function"), F]),
	choice(pairs([string("role")-string("assistant"), string("content")-null, string("tool_calls")-list([C])]), J).

stall :- hold(stall), assertz(stall_done), thread_exit(hung_up).

choice(M, pairs([string("choices")-list([pairs([string("index")-number(0), string("message")-M])])])).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The client

url(Port, U) :- format(atom(U), "http://127.0.0.1:~d/a2a", [Port]).

post(Port, Body, Headers, Code, Reply) :-
	url(Port, U),
	findall(request_header(N=V), member(N=V, Headers), Hs),
	catch(http_get(U, Reply, [status_code(Code), post(string('application/json', Body))|Hs]), E, (Code = none, Reply = E)).

% A JSON-RPC call with A2A-Version: 1.0 and Headers, the reply a json_chars//1 term, or http(Code, Text).

rpc(Port, Method, Params, Headers, J) :-
	format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"~s\",\"params\":~s}", [Method, Params]),
	post(Port, Body, ['A2A-Version'='1.0'|Headers], Code, R),
	(Code == 200 -> once(phrase(json_chars(J), R)) ; J = http(Code, R)).

% SendMessage with a text part, and options task(Id), context(Id), now (returnImmediately), hl(N) and
% headers(Headers).

send(Port, Text, Opts, J) :-
	format(chars(P), "{\"text\":\"~s\"}", [Text]),
	send_parts(Port, P, Opts, J).

send_parts(Port, Parts, Opts, J) :-
	msg_params(Parts, Opts, P),
	(memberchk(headers(Hs), Opts) -> true ; Hs = []),
	rpc(Port, "SendMessage", P, Hs, J).

msg_params(Parts, Opts, P) :-
	findall(F, (member(O, Opts), msg_field(O, F)), Fs),
	append(Fs, MF),
	(	memberchk(now, Opts) -> C = ",\"configuration\":{\"returnImmediately\":true}"
	;	memberchk(hl(N), Opts) -> format(chars(C), ",\"configuration\":{\"historyLength\":~d}", [N])
	;	C = []
	),
	(memberchk(mid(M), Opts) -> true ; M = "m1"),
	format(chars(P), "{\"message\":{\"messageId\":\"~s\",\"role\":\"ROLE_USER\",\"parts\":[~s]~s}~s}", [M, Parts, MF, C]).

msg_field(task(Id), F) :- format(chars(F), ",\"taskId\":\"~s\"", [Id]).
msg_field(context(Id), F) :- format(chars(F), ",\"contextId\":\"~s\"", [Id]).

get_task(Port, Id, Extra, Headers, J) :-
	format(chars(P), "{\"id\":\"~s\"~s}", [Id, Extra]),
	rpc(Port, "GetTask", P, Headers, J).

cancel(Port, Id, J) :-
	format(chars(P), "{\"id\":\"~s\"}", [Id]),
	rpc(Port, "CancelTask", P, [], J).

show(Label, J) :-
	describe(J, D),
	format("~w: ~s~n", [Label, D]),
	flush_output.

describe(http(Code, R), D) :- !, (is_list(R) -> format(chars(D), "HTTP ~w ~s", [Code, R]) ; format(chars(D), "HTTP ~w ~q", [Code, R])).
describe(pairs(Ps), D) :-
	memberchk(string("error")-pairs(E), Ps),
	!,
	memberchk(string("code")-number(C), E),
	memberchk(string("message")-string(M), E),
	(	memberchk(string("data")-list([pairs(I)]), E), memberchk(string("reason")-string(R), I) ->
		format(chars(D), "error ~d ~s (~s)", [C, M, R])
	;	format(chars(D), "error ~d ~s", [C, M])
	).
describe(pairs(Ps), D) :-
	memberchk(string("result")-R, Ps),
	!,
	result(R, D).

result(pairs(Rs), D) :-
	memberchk(string("task")-T, Rs),
	!,
	task(T, D).
result(pairs(Rs), D) :-
	memberchk(string("tasks")-list(Ts), Rs),
	!,
	memberchk(string("totalSize")-number(N), Rs),
	memberchk(string("pageSize")-number(Size), Rs),
	memberchk(string("nextPageToken")-string(Tok), Rs),
	length(Ts, L),
	maplist(state_of, Ts, Ss),
	format(chars(D), "~d of ~d, page ~d, next \"~s\": ~w", [L, N, Size, Tok, Ss]).
result(T, D) :-
	task(T, D).

task(pairs(T), D) :-
	memberchk(string("status")-pairs(St), T),
	state_of(pairs(T), S),
	(memberchk(string("message")-M, St) -> msg_text(M, MT) ; MT = "-"),
	(memberchk(string("history")-list(H), T) -> length(H, HN) ; HN = 0),
	(	memberchk(string("artifacts")-list(As), T) -> maplist(art_text, As, ATs), lines(ATs, "; ", AT)
	;	AT = "none"
	),
	format(chars(D), "~w \"~s\", history ~d, artifacts ~s", [S, MT, HN, AT]).

state_of(pairs(T), S) :-
	memberchk(string("status")-pairs(St), T),
	memberchk(string("state")-string(Cs), St),
	append("TASK_STATE_", Short, Cs),
	atom_chars(S, Short).

msg_text(pairs(M), Text) :-
	memberchk(string("parts")-list(Ps), M),
	maplist(part_text, Ps, Ts),
	append(Ts, Text).

part_text(pairs(P), T) :-
	(	memberchk(string("text")-string(T0), P) -> T = T0
	;	memberchk(string("raw")-string(B), P) -> append("raw ", B, T)
	;	memberchk(string("data")-J, P) -> once(phrase(json_chars(J), T0)), append("data ", T0, T)
	;	T = "?"
	).

art_text(pairs(A), T) :-
	memberchk(string("name")-string(N), A),
	memberchk(string("parts")-list(Ps), A),
	maplist(part_text, Ps, Ts),
	append(Ts, PT),
	(memberchk(string("description")-string(D), A) -> format(chars(T), "~s (~s): ~s", [N, D, PT]) ; format(chars(T), "~s: ~s", [N, PT])).

lines([], _, []).
lines([L], _, L) :- !.
lines([L|Ls], Sep, T) :- lines(Ls, Sep, T0), append([L, Sep, T0], T).

ids(pairs(Ps), Id, Ctx) :-
	memberchk(string("result")-R, Ps),
	(R = pairs(Rs), memberchk(string("task")-pairs(T), Rs) -> true ; R = pairs(T)),
	memberchk(string("id")-string(Id), T),
	memberchk(string("contextId")-string(Ctx), T).

listed(Port, Params, Headers, Label) :-
	rpc(Port, "ListTasks", Params, Headers, J),
	show(Label, J).

state_is(Port, Id, Headers, State) :-
	get_task(Port, Id, [], Headers, J),
	ids(J, _, _),
	J = pairs(Ps),
	memberchk(string("result")-T, Ps),
	state_of(T, State).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	forall(
		member(G, [a2a_serve(_, goal(agent), []), a2a_serve(tcp, goal(agent), []), a2a_serve(http(x), goal(agent), []),
			a2a_serve(http(1), nope, []), a2a_serve(http(1), goal(agent), nope),
			a2a_serve(http(1), goal(agent), [max_tasks(0)]), a2a_serve(http(1), goal(agent), [max_taks(1)]),
			a2a_serve(http(1), goal(agent), [keep(1)]), a2a_serve(http(1), goal(agent), [_]), a2a_serve(http(1), goal(agent), [card(nope)]),
			a2a_serve(http(1), goal(agent), [tokens([nope])]), a2a_serve(http(1), tools([], [bad]), [])]),
		(catch(G, error(E, _), true), format("error: ~q~n", [E]))),
	catch(a2a_status("x"), error(E1, _), true),
	format("outside a task: ~q~n", [E1]),
	catch(a2a_message_id(_), error(E2, _), true),
	format("outside a task: ~q~n", [E2]),
	tools(Ts),
	Card = card(tester, "Runs test tasks", '1.2.3', [skill(echo, "Echo", "Says it back", [test], ["echo hi"])],
		[provider('Example', 'https://example.org'), input_modes(["text/plain", "application/json"])]),
	thread_create(a2a_serve(http(3449), goal(agent), [card(Card), keep_alive(1), started(ready)]), T1, []),
	thread_create(a2a_serve(http(3450), goal(agent),
		[tokens(['tok-a'-a, 'tok-b'-b]), max_tasks(1), max_body(1000), ask_timeout(1), started(ready)]), T2, []),
	thread_create(http_server(model, [port('127.0.0.1':3452), started(ready)]), T4, []),
	thread_create(a2a_serve(http(3451), tools([base_url('http://127.0.0.1:3452/v1'), system("Be brief.")], Ts),
		[keep(4, 3600), started(ready)]), T3, []),
	wait_up(3449),
	wait_up(3450),
	wait_up(3451),
	wait_up(3452),
	maplist(phase, [card, protocol, tasks, turns, waiting, list_tasks, callers, tools, streams, subscribe, gone, log, failing_bridge]),
	forall(member(P, [3449, 3450, 3451, 3452]), http_stop_server(P, [])),
	forall(member(P, [3449, 3450, 3451]), (url(P, U), catch(http_get(U, _, [status_code(_)]), _, true))),
	catch(http_get('http://127.0.0.1:3452/stop', _, [status_code(_)]), _, true),
	maplist(thread_join, [T1, T2, T3, T4], Ss),
	format("stopped: ~w~n", [Ss]).

% Each phase once: one that fails or raises says so, and the next goes on.

phase(G) :-
	(	catch(G, E, (format("~w raised ~q~n", [G, E]), fail)) -> true
	;	format("~w failed~n", [G])
	).

card :-
	U = 'http://127.0.0.1:3449/.well-known/agent-card.json',
	http_get(U, C, [status_code(S), headers(Fs)]),
	format("card: ~d ~s~n", [S, C]),
	memberchk(etag(Tag), Fs),
	memberchk(cache_control(CC), Fs),
	format("cache: ~s~n", [CC]),
	http_get(U, _, [status_code(S2), request_header('If-None-Match'=Tag)]),
	format("card again: ~d~n", [S2]),
	http_get(U, R3, [status_code(S3), post(string('application/json', "{}"))]),
	format("card posted: ~d ~s", [S3, R3]),
	http_get('http://127.0.0.1:3450/.well-known/agent-card.json', C4, []),
	once(phrase(json_chars(pairs(Ps4)), C4)),
	memberchk(string("securitySchemes")-SS, Ps4),
	memberchk(string("securityRequirements")-SR, Ps4),
	once(phrase(json_chars(pairs([string("securitySchemes")-SS, string("securityRequirements")-SR])), Sec)),
	format("card with tokens: ~s~n", [Sec]),
	http_get('http://127.0.0.1:3451/.well-known/agent-card.json', C5, []),
	once(phrase(json_chars(pairs(Ps5)), C5)),
	memberchk(string("skills")-Sk, Ps5),
	once(phrase(json_chars(Sk), Sks)),
	format("card from tools: ~s~n", [Sks]).

protocol :-
	Get = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"GetTask\",\"params\":{\"id\":\"none\"}}",
	forall(member(L-Hs, [no_version-[], version_0_3-['A2A-Version'='0.3'], version_1_1-['A2A-Version'='1.1'],
			version_1_0_2-['A2A-Version'='1.0.2']]),
		(post(3449, Get, Hs, C, R), once(phrase(json_chars(J), R)), show(L, J), (C == 200 -> true ; format("status ~w~n", [C])))),
	forall(member(L-B, [parse_error-"{", no_jsonrpc-"{\"id\":1,\"method\":\"GetTask\"}", batch-"[]",
			no_method-"{\"jsonrpc\":\"2.0\",\"id\":\"x\",\"method\":\"Nope\"}",
			bad_params-"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"GetTask\",\"params\":[]}"]),
		(post(3449, B, ['A2A-Version'='1.0'], _, R), once(phrase(json_chars(J), R)), show(L, J))),
	forall(member(M, ['SendStreamingMessage', 'SubscribeToTask', 'CreateTaskPushNotificationConfig', 'GetExtendedAgentCard']),
		(atom_chars(M, Ms), rpc(3449, Ms, "{}", [], J), show(M, J))),
	rpc(3449, "GetTask", "{}", [], J1), show(no_id, J1),
	url(3449, U),
	http_get(U, R2, [status_code(C2)]),
	format("get: ~d ~s", [C2, R2]),
	http_get('http://127.0.0.1:3449/other', R3, [status_code(C3), post(string('application/json', "{}"))]),
	format("wrong path: ~d ~s", [C3, R3]),
	post(3449, Get, ['A2A-Version'='1.0', 'Origin'='http://evil.example'], C4, R4),
	format("evil origin: ~d ~s", [C4, R4]),
	send(3449, "echo hi", [headers(['Origin'='http://localhost:8080'])], J5), show(local_origin, J5),
	send_parts(3449, "{\"text\":\"a\",\"data\":1}", [], J6), show(two_contents, J6),
	send_parts(3449, "{\"raw\":\"!!\"}", [], J7), show(bad_base64, J7),
	rpc(3449, "SendMessage", "{\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"x\"}]}}", [], J8),
	show(agent_role, J8),
	rpc(3449, "SendMessage", "{\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_USER\",\"parts\":[]}}", [], J9),
	show(no_parts, J9),
	send_parts(3449, "{\"text\":\"x\",\"metadata\":5}", [], J10), show(bad_metadata, J10),
	send_parts(3449, "{\"text\":\"x\",\"mediaType\":1}", [], J11), show(bad_media_type, J11),
	send_parts(3449, "{\"text\":\"echo x\",\"metadata\":null,\"filename\":null}", [], J12), show(null_fields, J12),
	length(Big, 600000),
	maplist(=(' '), Big),
	http_get('http://127.0.0.1:3449/other', _, [status_code(C13), post(string('application/json', Big))]),
	format("wrong path, large body: ~w~n", [C13]).

tasks :-
	send(3449, "echo hello", [], J1), show(echo, J1),
	J1 = pairs(Ps1),
	memberchk(string("result")-pairs([string("task")-pairs(T1)]), Ps1),
	memberchk(string("status")-pairs(St1), T1),
	memberchk(string("timestamp")-string(TS), St1),
	(	length(TS, 24), append([Y, "-", Mo, "-", D, "T", H, ":", Mi, ":", S, ".", Ms, "Z"], TS),
		maplist(length, [Y, Mo, D, H, Mi, S, Ms], [4, 2, 2, 2, 2, 2, 3]) -> format("timestamp: ok~n")
	;	format("timestamp: ~s~n", [TS])
	),
	send(3449, "ids", [], J2), show(ids, J2),
	send(3449, "echo later", [now], J3), show(return_immediately, J3),
	ids(J3, Id3, _),
	until(state_is(3449, Id3, [], 'COMPLETED'), 200),
	get_task(3449, Id3, [], [], J4), show(later, J4),
	send(3449, "crash", [], J5), show(crash, J5),
	send(3449, "fail", [], J6), show(fail, J6),
	send(3449, "reject", [], J7), show(reject, J7),
	send(3449, "bad", [], J8), show(bad_reply, J8),
	send(3449, "artifacts", [], J9), show(artifacts, J9),
	send_parts(3449, "{\"data\":{\"x\":[1,true]},\"mediaType\":\"application/json\"}", [], J10), show(data, J10),
	send_parts(3449, "{\"text\":\"raw\"},{\"raw\":\"AA==\",\"mediaType\":\"image/png\"}", [], J15),
	show(media_type_refused, J15),
	send_parts(3449, "{\"text\":\"echo typed\"},{\"text\":\"x\",\"mediaType\":\" Text/Plain; charset=utf-8\"}", [], J16),
	show(media_type_parameters, J16),
	send_parts(3449, "{\"text\":\"raw\"},{\"raw\":\"AP+AQQ==\",\"filename\":\"b.bin\"}", [], J11), show(raw, J11),
	send(3449, "echo history", [hl(1)], J12), show(history_length_1, J12),
	send(3449, "echo Ã©", [], J13), show(text_as_sent, J13),
	send(3449, "badopt", [], J14), show(bad_artifact_option, J14).

turns :-
	send(3449, "ask", [], J1), show(ask, J1),
	ids(J1, Id, Ctx),
	send(3449, "Ada", [task(Id), context(Ctx)], J2), show(answer, J2),
	send(3449, "again", [task(Id)], J3), show(after_end, J3),
	send(3449, "x", [task("nope")], J4), show(unknown_task, J4),
	send(3449, "ask", [], J5),
	ids(J5, Id5, _),
	send(3449, "Bo", [task(Id5), context("other")], J6), show(wrong_context, J6),
	send(3449, "echo busy", [task(Id5), now], J7), show(answer_now, J7),
	until(state_is(3449, Id5, [], 'COMPLETED'), 200),
	get_task(3449, Id, ",\"historyLength\":0", [], J8), show(history_0, J8),
	get_task(3449, Id, ",\"historyLength\":1", [], J9), show(history_1, J9),
	get_task(3449, Id, ",\"historyLength\":-1", [], J10), show(history_negative, J10),
	get_task(3449, Id, [], [], J11), show(history_all, J11),
	send(3449, "askid", [mid("m-first")], J12),
	ids(J12, Id12, _),
	send(3449, "x", [task(Id12), mid("m-second")], J13), show(message_ids, J13).

% A blocking SendMessage waits on a thread of its own, while GetTask and ListTasks are answered; CancelTask kills.

waiting :-
	thread_create((send(3449, "hold k1", [], J), show(held, J)), T, []),
	until(working(Id), 200),
	get_task(3449, Id, [], [], J1), show(while_held, J1),
	assertz(released(k1)),
	thread_join(T, _),
	send(3449, "sleep", [now], J2),
	ids(J2, Id2, _),
	until(state_is(3449, Id2, [], 'WORKING'), 200),
	cancel(3449, Id2, J3), show(cancel, J3),
	until(cleaned, 200),
	format("cleanup ran: ~w~n", [true]),
	cancel(3449, Id2, J4), show(cancel_again, J4),
	cancel(3449, "nope", J5), show(cancel_unknown, J5),
	send(3449, "ask", [now], J6),
	ids(J6, Id6, _),
	until(state_is(3449, Id6, [], 'INPUT_REQUIRED'), 200),
	cancel(3449, Id6, J7), show(cancel_asking, J7).

working(Id) :-
	rpc(3449, "ListTasks", "{\"status\":\"TASK_STATE_WORKING\"}", [], J),
	J = pairs(Ps),
	memberchk(string("result")-pairs(Rs), Ps),
	memberchk(string("tasks")-list([pairs(T)]), Rs),
	memberchk(string("id")-string(Id), T).

% The bridge failing a request, here a stand-in for it, is an internal error over both bindings, ListTasks' too.

failing_bridge :-
	actor_spawn(stub_bridge, B, [thread(true)]),
	Srv = srv(B, _, _, _, _, _, _, _, 1, _, none, none),
	R = [a2a_version("1.0")],
	forall(member(M-Op, ["GetTask"-get("t"), "ListTasks"-list]), (
		format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"~s\",\"params\":{\"id\":\"t\"}}", [M]),
		stub_answer(a2a:rpc(Srv, local, R, Body), M),
		stub_answer(a2a:rest(Srv, local, R, Op, []), M)
	)),
	actor_exit(B, kill).

stub_bridge :-
	actor_recv(M),
	(M = '$call'(From, _) -> actor_reply(From, error(-32603, "Internal error")) ; true),
	stub_bridge.

stub_answer(G, M) :-
	(with_output_to(chars(Cs), G) -> true ; Cs = "no answer\n"),
	(append(_, ['\n', '\n'|Js], Cs) -> true ; Js = Cs),
	format("~s with the bridge failing: ~s~n", [M, Js]).

list_tasks :-
	listed(3449, "{}", [], all),
	listed(3449, "{\"pageSize\":2}", [], page_1),
	listed(3449, "{\"pageSize\":2,\"pageToken\":\"2\"}", [], page_2),
	listed(3449, "{\"pageSize\":2,\"pageToken\":\"21\"}", [], last_page),
	listed(3449, "{\"pageToken\":\"100000000000000000000000\"}", [], huge_token),
	listed(3449, "{\"status\":\"TASK_STATE_CANCELED\"}", [], canceled),
	listed(3449, "{\"status\":5}", [], canceled_by_number),
	listed(3449, "{\"status\":\"TASK_STATE_UNSPECIFIED\",\"pageSize\":1}", [], unspecified),
	listed(3449, "{\"statusTimestampAfter\":\"2999-01-01T00:00:00Z\"}", [], future),
	listed(3449, "{\"statusTimestampAfter\":\"2000-01-01T00:00:00.5+01:00\",\"pageSize\":1}", [], past),
	listed(3449, "{\"contextId\":\"nope\"}", [], no_context),
	listed(3449, "{\"pageSize\":0}", [], page_size_0),
	listed(3449, "{\"pageToken\":\"x\"}", [], bad_token),
	listed(3449, "{\"status\":\"DONE\"}", [], bad_status),
	listed(3449, "{\"statusTimestampAfter\":\"yesterday\"}", [], bad_time),
	rpc(3449, "ListTasks", "{\"status\":\"TASK_STATE_COMPLETED\",\"includeArtifacts\":true}", [], J),
	J = pairs(Ps),
	memberchk(string("result")-pairs(Rs), Ps),
	memberchk(string("tasks")-list(Tasks), Rs),
	findall(x, (member(pairs(T), Tasks), memberchk(string("artifacts")-_, T)), Xs),
	length(Xs, N),
	format("with artifacts: ~d~n", [N]).

callers :-
	A = headers(['Authorization'='Bearer tok-a']),
	B = headers(['Authorization'='Bearer tok-b']),
	send(3450, "echo hi", [], J1), show(no_token, J1),
	send(3450, "echo hi", [headers(['Authorization'='Bearer tok-c'])], J2), show(wrong_token, J2),
	length(Large, 600000),
	maplist(=(' '), Large),
	post(3450, Large, ['A2A-Version'='1.0'], C2b, _),
	format("no token, large body: ~w~n", [C2b]),
	send(3450, "echo a", [A], J3), show(caller_a, J3),
	send(3450, "echo a", [headers(['Authorization'='bEARER tok-a'])], J3a), show(scheme_any_case, J3a),
	send(3450, "echo a", [headers(['Authorization'='Bearer TOK-A'])], J3b), show(token_exact_case, J3b),
	ids(J3, Id, _),
	A = headers(AH),
	B = headers(BH),
	get_task(3450, Id, [], BH, J4), show(b_gets_a, J4),
	listed(3450, "{}", BH, b_lists),
	listed(3450, "{}", AH, a_lists),
	send(3450, "hold k2", [now, A], J5), show(holding, J5),
	ids(J5, Id5, _),
	send(3450, "echo a", [A], J6), show(max_tasks, J6),
	assertz(released(k2)),
	until(state_is(3450, Id5, AH, 'COMPLETED'), 200),
	send(3450, "echo b", [B], J7), show(after_release, J7),
	length(Big, 2000),
	maplist(=(' '), Big),
	post(3450, Big, ['A2A-Version'='1.0'|AH], C8, R8),
	format("too large: ~w ~s", [C8, R8]),
	socket_client_open('127.0.0.1':3450, S, []),
	format(S, "POST /a2a HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer tok-a\r\n\r\n", []),
	flush_output(S),
	read_line_to_string(S, L0),
	close(S),
	(append(L, "\r", L0) -> true ; L = L0),
	format("no length: ~s~n", [L]),
	send(3450, "ask", [A], J9), show(asking, J9),
	ids(J9, Id9, _),
	until(\+ state_is(3450, Id9, AH, 'INPUT_REQUIRED'), 200),
	get_task(3450, Id9, [], AH, J10), show(ask_timed_out, J10).

tools :-
	assertz(script(call("c1", "weather", "{\"city\":\"Paris\"}"))),
	assertz(script(text("Sunny in Paris."))),
	send(3451, "Weather in Paris?", [], J1), show(turn_1, J1),
	ids(J1, _, Ctx),
	assertz(script(text("You asked about Paris."))),
	send(3451, "What did I ask?", [context(Ctx)], J2), show(turn_2, J2),
	assertz(script(text("Hi."))),
	send(3451, "Hello", [], J3), show(new_context, J3),
	findall(Rs, retract(seen(Rs)), Seen),
	forall(member(Rs, Seen), format("model saw: ~w~n", [Rs])),
	send_parts(3451, "{\"url\":\"https://example.org/a.png\"}", [], J4), show(url_part, J4),
	send_parts(3451, "{\"data\":{\"q\":\"x\"}}", [], J5), show(data_part, J5),
	retract(seen(Rs5)),
	format("model saw: ~w~n", [Rs5]),
	assertz(script(stall)),
	send(3451, "Wait for it", [now], J6),
	ids(J6, Id6, _),
	until(stalled, 200),
	cancel(3451, Id6, J7), show(cancel_stalled, J7),
	assertz(released(stall)),
	until(stall_done, 500),
	retract(seen(_)),
	assertz(script(text("Fresh."))),
	send(3451, "A fifth context", [], J8), show(fifth_context, J8),
	assertz(script(text("No memory of that."))),
	send(3451, "What did I ask?", [context(Ctx)], J9), show(first_context_dropped, J9),
	findall(Rs9, retract(seen(Rs9)), Seen9),
	forall(member(Rs9, Seen9), format("model saw: ~w~n", [Rs9])).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Streams

% A streaming call read to its end: the status and content type, then each event, or the body if not a stream; K the
% keep-alive comments. The task's id is kept as first_task(Label, Id) once its first event is in.

stream_rpc(Port, Method, Params, Label, Lines, K) :-
	url(Port, U),
	format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"~s\",\"params\":~s}", [Method, Params]),
	http_open(U, S, [post(string('application/json', Body)), request_header('A2A-Version'='1.0'), status_code(Code),
		header(content_type, CT)]),
	(	append("text/event-stream", _, CT) ->
		sse_read(S, Label, none, [], 0, Evs, K),
		close(S),
		maplist(event_text, Evs, Ds)
	;	read_string(S, _, R),
		close(S),
		(append("application/json", _, CT) -> once(phrase(json_chars(J), R)), describe(J, D) ; append(D, "\n", R)),
		Ds = [D],
		K = 0
	),
	format(chars(H), "~w ~s", [Code, CT]),
	Lines = [H|Ds].

stream_msg(Text, Opts, Label, Lines, K) :-
	format(chars(Ps), "{\"text\":\"~s\"}", [Text]),
	msg_params(Ps, Opts, P),
	stream_rpc(3449, "SendStreamingMessage", P, Label, Lines, K).

shown(Label, Lines) :-
	format("~w:~n", [Label]),
	forall(member(L, Lines), format("  ~s~n", [L])).

sse_read(S, Label, Kind, Acc, K0, Evs, K) :-
	read_line_to_string(S, L),
	(	L == end_of_file -> reverse(Acc, Evs), K = K0
	;	L == [] -> sse_read(S, Label, none, Acc, K0, Evs, K)
	;	L == ": keep-alive" -> K1 is K0 + 1, sse_read(S, Label, Kind, Acc, K1, Evs, K)
	;	L == "event: error" -> sse_read(S, Label, error, Acc, K0, Evs, K)
	;	append("data: ", D, L) ->
		once(phrase(json_chars(J), D)),
		(Kind == error -> Ev = error(J) ; Ev = data(J)),
		(Acc == [], ids(J, Id, _) -> assertz(first_task(Label, Id)) ; true),
		sse_read(S, Label, none, [Ev|Acc], K0, Evs, K)
	;	format("odd line: ~s~n", [L]),
		sse_read(S, Label, Kind, Acc, K0, Evs, K)
	).

event_text(error(J), D) :- describe(J, D0), append("event error: ", D0, D).
event_text(data(pairs(Ps)), D) :-
	(memberchk(string("id")-number(7), Ps) -> true ; format("wrong id~n")),
	memberchk(string("result")-pairs([string(K)-V]), Ps),
	event_kind(K, V, D).

event_kind("task", T, D) :- task(T, D0), append("task ", D0, D).
event_kind("statusUpdate", pairs(U), D) :-
	(	memberchk(string("taskId")-string(_), U), memberchk(string("contextId")-string(_), U) -> true
	;	format("no ids~n")
	),
	memberchk(string("status")-pairs(St), U),
	state_of(pairs([string("status")-pairs(St)]), S),
	(memberchk(string("message")-M, St) -> msg_text(M, MT) ; MT = "-"),
	format(chars(D), "status ~w \"~s\"", [S, MT]).
event_kind("artifactUpdate", pairs(U), D) :-
	memberchk(string("artifact")-A, U),
	art_text(A, AT),
	(memberchk(string("append")-boolean(true), U) -> Ap = " append" ; Ap = []),
	(memberchk(string("lastChunk")-boolean(true), U) -> La = " last" ; La = []),
	format(chars(D), "artifact ~s~s~s", [AT, Ap, La]).

% A task streamed to its end, one that asks and is answered on a second stream while a subscription to it stays open
% till it ends, a cancel, and the errors, which come as plain JSON.

streams :-
	stream_msg("stream", [], s1, L1, _), shown(stream, L1),
	stream_msg("ask", [], s2, L2, _), shown(stream_ask, L2),
	first_task(s2, Id2),
	format(chars(P2), "{\"id\":\"~s\"}", [Id2]),
	thread_create((stream_rpc(3449, "SubscribeToTask", P2, s2a, L2a, _), assertz(streamed(s2a, L2a, 0))), T2, []),
	until(first_task(s2a, _), 200),
	stream_msg("Ada", [task(Id2)], s3, L3, _),
	thread_join(T2, _),
	retract(streamed(s2a, L2a, _)), shown(subscribe_asking, L2a),
	shown(stream_answer, L3),
	stream_msg("echo hi", [hl(0)], s4, L4, _), shown(stream_history_0, L4),
	thread_create((stream_msg("sleep", [], s5, L5, _), assertz(streamed(s5, L5, 0))), T5, []),
	until(first_task(s5, _), 200),
	first_task(s5, Id5),
	until(state_is(3449, Id5, [], 'WORKING'), 200),
	cancel(3449, Id5, J5), show(cancel_streamed, J5),
	thread_join(T5, _),
	retract(streamed(s5, L5, _)), shown(stream_canceled, L5),
	stream_rpc(3449, "SubscribeToTask", P2, s6, L6, _), shown(subscribe_ended, L6),
	stream_rpc(3449, "SubscribeToTask", "{\"id\":\"nope\"}", s7, L7, _), shown(subscribe_unknown, L7),
	stream_rpc(3449, "SendStreamingMessage", "{\"message\":{}}", s8, L8, _), shown(stream_bad_params, L8),
	stream_rpc(3450, "SubscribeToTask", P2, s9, L9, _), shown(stream_no_token, L9).

% A subscriber to a waiting task gets the task, a keep-alive comment a second, and the task's end.

subscribe :-
	send(3449, "hold k3", [now], J1),
	ids(J1, Id1, _),
	until(state_is(3449, Id1, [], 'WORKING'), 200),
	format(chars(P), "{\"id\":\"~s\"}", [Id1]),
	thread_create((stream_rpc(3449, "SubscribeToTask", P, sub, L, K), assertz(streamed(sub, L, K))), T, []),
	until(first_task(sub, _), 200),
	sleep(1.6),
	assertz(released(k3)),
	thread_join(T, _),
	retract(streamed(sub, L, K)),
	shown(subscribed, L),
	(K >= 1 -> format("keep-alive comments: yes~n") ; format("keep-alive comments: ~w~n", [K])).

% A client that hangs up mid-stream: its stream ends quietly at the next write, and the server goes on.

gone :-
	url(3449, U),
	msg_params("{\"text\":\"hold k4\"}", [], P),
	format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"SendStreamingMessage\",\"params\":~s}", [P]),
	http_open(U, S, [post(string('application/json', Body)), request_header('A2A-Version'='1.0')]),
	sse_read_first(S, J),
	close(S),
	ids(J, Id, _),
	sleep(2.2),
	assertz(released(k4)),
	until(state_is(3449, Id, [], 'COMPLETED'), 200),
	state_is(3449, Id, [], St),
	format("after the client hung up: ~w~n", [St]).

sse_read_first(S, J) :-
	read_line_to_string(S, L),
	(append("data: ", D, L) -> once(phrase(json_chars(J), D)) ; sse_read_first(S, J)).

% The bridge's log of a task's changes: cut back to the latest 100 when it reaches 200, and a stream further behind
% than it reaches gets the whole artifacts and the status instead; and an error event.

log :-
	findall(N, between(1, 300, N), Ns),
	foldl(log_change, Ns, 1-log(0, []), Seq-log(Len, Chs)),
	length(Chs, Len1),
	format("log: seq ~d, ~d kept (~d)~n", [Seq, Len, Len1]),
	Arts = [art("a", "out", none, [text("x", [])])],
	T = t("t", "c", local, none, working, none, 0, Arts, [], Seq, false, log(Len, Chs), []),
	a2a:news(T, 1, events(Evs1, S1)),
	maplist(change_text, Evs1, Ds1),
	format("behind by 300: ~w at ~d~n", [Ds1, S1]),
	a2a:news(T, 201, events(Evs2, S2)),
	length(Evs2, N2),
	Evs2 = [First|_],
	change_text(First, D2),
	format("behind by 100: ~d from ~w at ~d~n", [N2, D2, S2]),
	a2a:news(T, 200, events(Evs3, _)),
	length(Evs3, N3),
	format("behind by 101: ~d~n", [N3]),
	(a2a:news(T, Seq, R4) -> format("caught up: ~q~n", [R4]) ; format("caught up: waits~n")),
	a2a:sse(user_output, error(number(7), -32001, "Task not found")).

log_change(N, Seq0-Log0, Seq-Log) :- a2a:logged(status(working, none, N), Seq0, Log0, Seq, Log).

change_text(status(S, _, Q), status(S, Q)).
change_text(artifact(art(_, Name, _, Ps), Append, _), artifact(Name, N, Append)) :- length(Ps, N).
