% Driver for tests/misc/a2a_rest.sh: library(a2a)'s HTTP+JSON binding, both sides. Servers on 3488 (loopback, a goal
% agent, both bindings, keep_alive(1)), 3489 (HTTP+JSON only, behind two callers' tokens, with max_body(1000)), 3490
% (JSON-RPC only), 3491 (path '/', HTTP+JSON first, url(...) naming agent.example, max_tasks(1)) and 3493 (a path
% clients encode); and a stub on 3492 serving what the server never sends, for the calling side: cards listing
% bindings in other orders, a tenant, errors with reasons A2A doesn't name, error events, and replies that aren't
% A2A's.

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(actors)).
:- use_module(library(sockets)).
:- use_module(library(yall)).
:- use_module(library(gen_server)).
:- use_module(library(http/http_client)).
:- use_module(library(http/http_open)).
:- use_module(library(http/thread_httpd)).
:- consult(agents).

:- dynamic(up/1).
:- dynamic(seen/2).
:- dynamic(first_event/0).

ready(Port) :- assertz(up(Port)).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Requests over HTTP+JSON, as a client would send them

% Method to Path on Port with A2A-Version: 1.0, unless Headers give it, as none to leave it out, and Headers, Body
% none or JSON text; Code and the reply's text.

req(Method, Port, Path, Headers, Body, Code, Reply) :-
	format(atom(U), "http://127.0.0.1:~d~s", [Port, Path]),
	(	select('A2A-Version'=none, Headers, Hs1) -> Hs0 = Hs1
	;	memberchk('A2A-Version'=_, Headers) -> Hs0 = Headers
	;	Hs0 = ['A2A-Version'='1.0'|Headers]
	),
	findall(request_header(N=V), member(N=V, Hs0), Hs),
	(Body == none -> Post = [] ; Post = [post(string('application/json', Body))]),
	append([[method(Method)|Post], Hs, [status_code(Code)]], Os),
	catch(http_get(U, Reply, Os), E, (Code = none, Reply = E)).

show(Label, Method, Port, Path, Headers, Body) :-
	req(Method, Port, Path, Headers, Body, Code, R),
	shown(Label, Code, R).

shown(Label, Code, R) :-
	(	Code == none -> format("~w: raised ~q~n", [Label, R])
	;	catch(once(phrase(json_chars(J), R)), _, fail) -> describe(J, D), format("~w: ~w ~s~n", [Label, Code, D])
	;	format("~w: ~w ~s", [Label, Code, R])
	),
	flush_output.

% A reply's JSON, as text a test can show: an error, a task, a list of them, or else the JSON itself.

describe(pairs(Ps), D) :-
	memberchk(string("jsonrpc")-_, Ps),
	!,
	(	memberchk(string("error")-pairs(E), Ps) ->
		memberchk(string("code")-number(C), E),
		memberchk(string("message")-string(M), E),
		format(chars(D), "JSON-RPC error ~d ~s", [C, M])
	;	D = "JSON-RPC result"
	).
describe(pairs(Ps), D) :-
	memberchk(string("error")-pairs(E), Ps),
	!,
	memberchk(string("code")-number(C), E),
	memberchk(string("status")-string(St), E),
	memberchk(string("message")-string(M), E),
	(	memberchk(string("details")-list([pairs(I)]), E), memberchk(string("reason")-string(R), I) -> true
	;	R = "no reason"
	),
	format(chars(D), "error ~d ~s ~s (~s)", [C, St, M, R]).
describe(pairs(Ps), D) :-
	memberchk(string("task")-T, Ps),
	!,
	task(T, D0),
	append("task ", D0, D).
describe(pairs(Ps), D) :-
	memberchk(string("tasks")-list(Ts), Ps),
	!,
	memberchk(string("totalSize")-number(N), Ps),
	memberchk(string("pageSize")-number(Size), Ps),
	memberchk(string("nextPageToken")-string(Tok), Ps),
	length(Ts, L),
	maplist(listed_state, Ts, Ss),
	(Tok == [] -> More = "no next page" ; More = "a next page"),
	format(chars(D), "~d of ~d, page ~d, ~s: ~w", [L, N, Size, More, Ss]).
describe(pairs(Ps), D) :-
	memberchk(string("status")-_, Ps),
	!,
	task(pairs(Ps), D).
describe(J, D) :-
	once(phrase(json_chars(J), D)).

task(pairs(T), D) :-
	memberchk(string("status")-pairs(St), T),
	state_of(pairs(T), S),
	(memberchk(string("message")-M, St) -> msg_text(M, MT) ; MT = "-"),
	(memberchk(string("history")-list(H), T) -> length(H, HN) ; HN = 0),
	(	memberchk(string("artifacts")-list(As), T) -> maplist(art_text, As, ATs), lines(ATs, "; ", AT)
	;	AT = "none"
	),
	format(chars(D), "~w \"~s\", history ~d, artifacts ~s", [S, MT, HN, AT]).

listed_state(pairs(T), S) :-
	state_of(pairs(T), S0),
	(memberchk(string("artifacts")-list([_|_]), T) -> atom_concat(S0, '+artifacts', S) ; S = S0).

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
	;	memberchk(string("data")-J, P) -> once(phrase(json_chars(J), T0)), append("data ", T0, T)
	;	T = "?"
	).

art_text(pairs(A), T) :-
	memberchk(string("name")-string(N), A),
	memberchk(string("parts")-list(Ps), A),
	maplist(part_text, Ps, Ts),
	append(Ts, PT),
	format(chars(T), "~s: ~s", [N, PT]).

lines([], _, []).
lines([L], _, L) :- !.
lines([L|Ls], Sep, T) :- lines(Ls, Sep, T0), append([L, Sep, T0], T).

% SendMessage's body for a text, with the message's fields such as taskId, or a configuration after the message.

message(Text, Extra, Body) :-
	(append(",\"configuration\"", _, Extra) -> In = [], Top = Extra ; In = Extra, Top = []),
	format(chars(Body), "{\"message\":{\"messageId\":\"m1\",\"role\":\"ROLE_USER\",\"parts\":[{\"text\":\"~s\"}]~s}~s}",
		[Text, In, Top]).

send(Port, Hs, Text, Extra, Code, J) :-
	message(Text, Extra, Body),
	req(post, Port, "/a2a/message:send", Hs, Body, Code, R),
	once(phrase(json_chars(J), R)).

task_ids(pairs(Ps), Id, Ctx) :-
	(memberchk(string("task")-pairs(T), Ps) -> true ; T = Ps),
	memberchk(string("id")-string(Id), T),
	memberchk(string("contextId")-string(Ctx), T).

state_is(Port, Hs, Id, State) :-
	state_at(Port, "/a2a", Hs, Id, State).

state_at(Port, Base, Hs, Id, State) :-
	append([Base, "/tasks/", Id], P),
	req(get, Port, P, Hs, none, 200, R),
	once(phrase(json_chars(J), R)),
	state_of(J, State).

% A request written as it is, for headers http_open/3 writes its own way: the reply's status line.

raw(Port, Head, Line) :-
	socket_client_open('127.0.0.1':Port, S, []),
	format(S, "~s", [Head]),
	flush_output(S),
	read_line_to_string(S, Line0),
	read_string(S, _, _),
	close(S),
	(append(Line, "\r", Line0) -> true ; Line = Line0).

raw_shown(Label, Port, Head) :-
	raw(Port, Head, Line),
	format("~w: ~s~n", [Label, Line]).

% A HEAD's status line, and whether a body came after its headers.

head_shown(Label, Port, Path) :-
	format(chars(Head), "HEAD ~s HTTP/1.1\r\nHost: 127.0.0.1\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n", [Path]),
	socket_client_open('127.0.0.1':Port, S, []),
	format(S, "~s", [Head]),
	flush_output(S),
	read_string(S, _, All),
	close(S),
	append(Line, ['\r', '\n'|_], All),
	!,
	(append(_, ['\r', '\n', '\r', '\n'|Body], All), Body \== [] -> B = "a body" ; B = "no body"),
	format("~w: ~s, ~s~n", [Label, Line, B]).

% A stream read to its end: its status and content type, each event, or the body if it isn't one, and with KA true
% whether keep-alive comments came; first_event is asserted as the first event comes.

stream(Method, Port, Path, Body, Label) :- stream(Method, Port, Path, Body, Label, false).

stream(Method, Port, Path, Body, Label, KA) :-
	format(atom(U), "http://127.0.0.1:~d~s", [Port, Path]),
	(Body == none -> Post = [] ; Post = [post(string('application/json', Body))]),
	append([method(Method)|Post], [request_header('A2A-Version'='1.0'), status_code(Code), header(content_type, CT)], Os),
	http_open(U, S, Os),
	(	append("text/event-stream", _, CT) -> events(S, none, [], 0, Evs, K), close(S)
	;	read_string(S, _, R), close(S), once(phrase(json_chars(J), R)), describe(J, D), Evs = [D], K = 0
	),
	format("~w: ~w ~s~n", [Label, Code, CT]),
	forall(member(E, Evs), format("  ~s~n", [E])),
	(KA == true, K > 0 -> format("  (keep-alive comments)~n") ; true).

events(S, Kind, Acc, K0, Evs, K) :-
	read_line_to_string(S, L),
	(	L == end_of_file -> reverse(Acc, Evs), K = K0
	;	L == [] -> events(S, none, Acc, K0, Evs, K)
	;	L == ": keep-alive" -> K1 is K0 + 1, events(S, Kind, Acc, K1, Evs, K)
	;	L == "event: error" -> events(S, error, Acc, K0, Evs, K)
	;	append("data: ", D, L) ->
		once(phrase(json_chars(J), D)),
		event_text(Kind, J, E),
		(Acc == [] -> assertz(first_event) ; true),
		events(S, none, [E|Acc], K0, Evs, K)
	;	format(chars(E), "odd line: ~s", [L]),
		events(S, Kind, [E|Acc], K0, Evs, K)
	).

event_text(error, J, E) :- !, describe(J, D), append("event error: ", D, E).
event_text(_, pairs([string(K)-V]), E) :- event_kind(K, V, E), !.
event_text(_, J, E) :- describe(J, D), append("odd event: ", D, E).

event_kind("task", T, D) :- task(T, D0), append("task ", D0, D).
event_kind("statusUpdate", pairs(U), D) :-
	memberchk(string("taskId")-string(_), U),
	memberchk(string("contextId")-string(_), U),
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

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The stub: cards under /restfirst, /mixed and /tenant, HTTP+JSON under /rest and JSON-RPC at /rpc, answering by the
% message's text, and keeping each request's method and URI as it came

stub(R) :-
	memberchk(path(P), R),
	memberchk(request_uri(U), R),
	memberchk(method(M), R),
	(memberchk(content_length(L), R), integer(L), L > 0 -> http_read_data(R, Body, [to(chars)]) ; Body = []),
	(	append(Dir, "/.well-known/agent-card.json", P) -> stub_card(Dir)
	;	assertz(seen(M, U)),
		(catch(once(phrase(json_chars(J), Body)), _, fail) -> true ; J = none),
		(J \== none, json_text(J, T) -> true ; T = []),
		stub_reply(P, T)
	).

json_text(pairs(Ps), T) :-
	(memberchk(string("message")-pairs(Ms), Ps) -> true ; memberchk(string("params")-pairs(Qs), Ps), memberchk(string("message")-pairs(Ms), Qs)),
	memberchk(string("parts")-list([pairs(Pt)|_]), Ms),
	memberchk(string("text")-string(T), Pt).

stub_card(Dir) :-
	stub_interfaces(Dir, Is),
	format(chars(C), "{\"name\":\"stub\",\"description\":\"A stub\",\"version\":\"1\",\"supportedInterfaces\":[~s],\"capabilities\":{\"streaming\":true},\"defaultInputModes\":[\"text/plain\"],\"defaultOutputModes\":[\"text/plain\"],\"skills\":[]}", [Is]),
	format("Content-type: application/json~n~n~s", [C]).

stub_interfaces("/restfirst",
	"{\"url\":\"http://127.0.0.1:3492/rest/\",\"protocolBinding\":\"HTTP+JSON\",\"protocolVersion\":\"1.0\"},{\"url\":\"http://127.0.0.1:3492/rpc\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"1.0\"}").
stub_interfaces("/mixed",
	"{\"url\":\"http://127.0.0.1:3492/grpc\",\"protocolBinding\":\"GRPC\",\"protocolVersion\":\"1.0\"},{\"url\":\"http://127.0.0.1:3492/rest03\",\"protocolBinding\":\"HTTP+JSON\",\"protocolVersion\":\"0.3\"},{\"url\":\"http://127.0.0.1:3492/rest?x=1\",\"protocolBinding\":\"HTTP+JSON\",\"protocolVersion\":\"1.0\"},{\"url\":\"http://127.0.0.1:3492/rpc\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"1.0\"}").
stub_interfaces("/tenant",
	"{\"url\":\"http://127.0.0.1:3492/rest\",\"protocolBinding\":\"HTTP+JSON\",\"protocolVersion\":\"1.0\",\"tenant\":\"t 1/\\u00e9\"}").

stub_reply("/rpc", T) :-
	!,
	stub_task(completed, T, J),
	format(chars(R), "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}", [J]),
	format("Content-type: application/json~n~n~s", [R]).
stub_reply(P, T) :-
	(append(_, "/message:send", P) ; append(_, "/message:stream", P)),
	!,
	(append(Cmd, [' '|_], T) -> true ; Cmd = T),
	stub_answer(Cmd, T).
stub_reply(_, _) :-
	error_json(404, "NOT_FOUND", "Task not found", "TASK_NOT_FOUND", E),
	format("Status: 404 Not Found~nContent-type: application/json~n~n~s", [E]).

stub_answer("unknown-reason", _) :-
	!,
	error_json(400, "INVALID_ARGUMENT", "odd", "NOPE", E),
	format("Status: 400 Bad Request~nContent-type: application/json~n~n~s", [E]).
stub_answer("plain-500", _) :- !, format("Status: 500 Internal Server Error~nContent-type: text/plain~n~noops~n").
stub_answer("not-json", _) :- !, format("Content-type: application/json~n~n<html>~n").
stub_answer("message", _) :-
	!,
	format("Content-type: application/json~n~n{\"message\":{\"messageId\":\"x\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"just a message\"}],\"contextId\":\"c9\"}}").
stub_answer("err-event", T) :-
	!,
	stub_task(working, T, J),
	error_json(404, "NOT_FOUND", "gone", "TASK_NOT_FOUND", E),
	format("Content-type: text/event-stream~n~ndata: {\"task\":~s}~n~nevent: error~ndata: ~s~n~n", [J, E]).
stub_answer("err-code", T) :-
	!,
	stub_task(working, T, J),
	format("Content-type: text/event-stream~n~ndata: {\"task\":~s}~n~nevent: error~ndata: {\"error\":{\"code\":503,\"status\":\"UNAVAILABLE\",\"message\":\"later\"}}~n~n", [J]).
stub_answer("err-nocode", T) :-
	!,
	stub_task(working, T, J),
	format("Content-type: text/event-stream~n~ndata: {\"task\":~s}~n~nevent: error~ndata: {\"error\":{\"status\":\"UNAVAILABLE\",\"message\":\"later\"}}~n~n", [J]).
stub_answer("err-empty", T) :-
	!,
	stub_task(working, T, J),
	format("Content-type: text/event-stream~n~ndata: {\"task\":~s}~n~nevent: error~ndata: {\"error\":{}}~n~n", [J]).
stub_answer("err-name", T) :-
	!,
	stub_task(working, T, J),
	format("Content-type: text/event-stream~n~nevent: error~ndata: {\"task\":~s}~n~n", [J]).
stub_answer("pre-error", _) :-
	!,
	error_json(404, "NOT_FOUND", "no such task", "TASK_NOT_FOUND", E),
	format("Status: 404 Not Found~nContent-type: application/json~n~n~s", [E]).
stub_answer(_, T) :-
	stub_task(completed, T, J),
	format("Content-type: application/json~n~n{\"task\":~s}", [J]).

stub_task(State, Text, J) :-
	upcase_atom(State, S),
	format(chars(J), "{\"id\":\"t1\",\"contextId\":\"c1\",\"status\":{\"state\":\"TASK_STATE_~w\",\"message\":{\"messageId\":\"r1\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"~s\"}]}}}", [S, Text]).

error_json(Code, Status, Msg, Reason, E) :-
	format(chars(E), "{\"error\":{\"code\":~d,\"status\":\"~s\",\"message\":\"~s\",\"details\":[{\"@type\":\"type.googleapis.com/google.rpc.ErrorInfo\",\"reason\":\"~s\",\"domain\":\"a2a-protocol.org\"}]}}",
		[Code, Status, Msg, Reason]).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	forall(
		member(B, [[], [foo], x, [jsonrpc, jsonrpc], [_], [http_json|_]]),
		(catch(a2a_serve(http(1), goal(agent), [bindings(B)]), error(E, _), true), format("bindings: ~q~n", [E]))),
	thread_create(a2a_serve(http(3488), goal(agent), [keep_alive(1), started(ready)]), T1, []),
	thread_create(a2a_serve(http(3489), goal(agent), [tokens(['tok-a'-a, 'tok-b'-b]), bindings([http_json]),
		max_body(1000), started(ready)]), T2, []),
	thread_create(a2a_serve(http(3490), goal(agent), [bindings([jsonrpc]), started(ready)]), T3, []),
	thread_create(a2a_serve(http(3491), goal(agent), [bindings([http_json, jsonrpc]), path('/'),
		url('http://agent.example:3491/'), max_tasks(1), started(ready)]), T4, []),
	thread_create(http_server(stub, [port('127.0.0.1':3492), started(ready)]), T5, []),
	thread_create(a2a_serve(http(3493), goal(agent), [path("/my agé"), started(ready)]), T6, []),
	forall(member(P, [3488, 3489, 3490, 3491, 3492, 3493]), until(up(P), 200)),
	maplist(phase, [cards, basics, tasks, cancels, routes, streams, guards, callers, bindings, client, choice,
		client_errors]),
	forall(member(P, [3488, 3489, 3490, 3491, 3492, 3493]), http_stop_server(P, [])),
	forall(member(P, [3488, 3489, 3490, 3491, 3492, 3493]),
		(format(atom(U), "http://127.0.0.1:~d/", [P]), catch(http_get(U, _, [status_code(_)]), _, true))),
	maplist(thread_join, [T1, T2, T3, T4, T5, T6], Ss),
	format("stopped: ~w~n", [Ss]).

phase(G) :-
	(	catch(G, E, (format("~w raised ~q~n", [G, E]), fail)) -> true
	;	format("~w failed~n", [G])
	).

% Each card lists the bindings served, in the order given, every one at the same URL.

cards :-
	forall(member(P, [3488, 3489, 3490, 3491]), (
		format(atom(U), "http://127.0.0.1:~d/.well-known/agent-card.json", [P]),
		http_get(U, C, []),
		once(phrase(json_chars(pairs(Ps)), C)),
		memberchk(string("supportedInterfaces")-Is, Ps),
		once(phrase(json_chars(Is), Cs)),
		format("card ~d: ~s~n", [P, Cs])
	)).

% The version check, sends and gets, an id given encoded, and the errors, each with its HTTP status.

basics :-
	message("echo hi", [], M),
	show(no_version, post, 3488, "/a2a/message:send", ['A2A-Version'=none], M),
	show(empty_version, post, 3488, "/a2a/message:send", ['A2A-Version'=''], M),
	show(version_0_3, post, 3488, "/a2a/message:send", ['A2A-Version'='0.3'], M),
	show(version_1_0_2, post, 3488, "/a2a/message:send", ['A2A-Version'='1.0.2'], M),
	send(3488, [], "echo hello", [], C1, J1), describe(J1, D1), format("send: ~w ~s~n", [C1, D1]),
	task_ids(J1, Id, Ctx),
	append("/a2a/tasks/", Id, G),
	show(get, get, 3488, G, [], none),
	append(G, "?historyLength=1", G1), show(history_1, get, 3488, G1, [], none),
	append(G, "?historyLength=0&historyLength=1", G2), show(history_last_given, get, 3488, G2, [], none),
	append(G, "?historyLength=x", G3), show(history_bad, get, 3488, G3, [], none),
	append(G, "?historyLength=-1", G4), show(history_negative, get, 3488, G4, [], none),
	append(G, "?historyLength=", G7), show(history_empty, get, 3488, G7, [], none),
	append(G, "?other=1", G5), show(field_ignored, get, 3488, G5, [], none),
	findall(E, (member(C, Id), char_code(C, X), format(chars(E), "%~16r", [X])), Es),
	append(Es, Enc),
	append("/a2a/tasks/", Enc, G6), show(id_encoded, get, 3488, G6, [], none),
	show(unknown, get, 3488, "/a2a/tasks/nope", [], none),
	show(slash_encoded, get, 3488, "/a2a/tasks/no%2Fpe", [], none),
	format(chars(Ctx1), "\"contextId\":\"~s\"", [Ctx]),
	format(chars(B2), "{\"message\":{\"messageId\":\"m2\",\"role\":\"ROLE_USER\",\"parts\":[{\"text\":\"echo again\"}],~s}}",
		[Ctx1]),
	show(same_context, post, 3488, "/a2a/message:send", [], B2),
	format(chars(L1), "/a2a/tasks?contextId=~s", [Ctx]), show(list_context, get, 3488, L1, [], none),
	format(chars(L2), "/a2a/tasks?contextId=~s&pageSize=1", [Ctx]), show(list_page, get, 3488, L2, [], none),
	format(chars(L3), "/a2a/tasks?contextId=~s&pageSize=1&pageToken=1&historyLength=0", [Ctx]),
	show(list_next_page, get, 3488, L3, [], none),
	show(list_status, get, 3488, "/a2a/tasks?status=TASK_STATE_REJECTED", [], none),
	format(chars(L4), "/a2a/tasks?contextId=~s&status=3", [Ctx]), show(list_status_number, get, 3488, L4, [], none),
	format(chars(L5), "/a2a/tasks?contextId=~s&status=7", [Ctx]), show(list_status_other, get, 3488, L5, [], none),
	show(list_empty_values, get, 3488, "/a2a/tasks?contextId=&pageToken=&status=&pageSize=&includeArtifacts=", [], none),
	show(list_last_empty, get, 3488, "/a2a/tasks?pageSize=x&pageSize=", [], none),
	forall(member(Q, ["pageSize=0", "pageSize=x", "status=DONE", "includeArtifacts=yes", "statusTimestampAfter=now",
			"pageToken=-3"]),
		(append("/a2a/tasks?", Q, LQ), atom_chars(A, Q), show(A, get, 3488, LQ, [], none))),
	show(no_body, post, 3488, "/a2a/message:send", [], ""),
	show(parse_error, post, 3488, "/a2a/message:send", [], "{"),
	show(not_object, post, 3488, "/a2a/message:send", [], "[1]"),
	show(no_message, post, 3488, "/a2a/message:send", [], "{}"),
	show(jsonrpc_envelope, post, 3488, "/a2a/message:send", [],
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"SendMessage\",\"params\":{}}").

% Tasks that ask, artifacts, a reject, and continuing one by its id.

tasks :-
	send(3488, [], "ask", [], _, J1), describe(J1, D1), format("ask: ~s~n", [D1]),
	task_ids(J1, Id, Ctx),
	format(chars(X), ",\"taskId\":\"~s\",\"contextId\":\"~s\"", [Id, Ctx]),
	send(3488, [], "Ada", X, _, J2), describe(J2, D2), format("answered: ~s~n", [D2]),
	send(3488, [], "artifacts", [], _, J3), describe(J3, D3), format("artifacts: ~s~n", [D3]),
	task_ids(J3, _, Ctx3),
	format(chars(L), "/a2a/tasks?contextId=~s&includeArtifacts=TRUE", [Ctx3]),
	show(list_with_artifacts, get, 3488, L, [], none),
	format(chars(L0), "/a2a/tasks?contextId=~s", [Ctx3]),
	show(list_without_artifacts, get, 3488, L0, [], none),
	send(3488, [], "reject", [], _, J4), describe(J4, D4), format("reject: ~s~n", [D4]),
	send(3488, [], "ended", ",\"taskId\":\"nope\"", C5, J5), describe(J5, D5), format("unknown task: ~w ~s~n", [C5, D5]),
	task_ids(J4, Id4, _),
	format(chars(X6), ",\"taskId\":\"~s\"", [Id4]),
	send(3488, [], "more", X6, C6, J6), describe(J6, D6), format("ended task: ~w ~s~n", [C6, D6]).

% CancelTask: the id is the path's, whatever the body holds, and a POST without a body needs no Content-Length.

cancels :-
	send(3488, [], "hold c1", ",\"configuration\":{\"returnImmediately\":true}", _, J1),
	task_ids(J1, Id1, _),
	send(3488, [], "hold c2", ",\"configuration\":{\"returnImmediately\":true}", _, J2),
	task_ids(J2, Id2, _),
	until(state_is(3488, [], Id1, 'WORKING'), 200),
	until(state_is(3488, [], Id2, 'WORKING'), 200),
	format(chars(H1), "POST /a2a/tasks/~s:cancel HTTP/1.1\r\nHost: 127.0.0.1\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n",
		[Id1]),
	raw_shown(cancel_without_length, 3488, H1),
	state_is(3488, [], Id1, S1), format("cancelled: ~w~n", [S1]),
	format(chars(C2), "/a2a/tasks/~s:cancel", [Id2]),
	format(chars(B2), "{\"id\":\"~s\"}", [Id1]),
	show(cancel_body_ignored, post, 3488, C2, [], B2),
	show(cancel_again, post, 3488, C2, [], "{}"),
	show(cancel_unknown, post, 3488, "/a2a/tasks/nope:cancel", [], "{}"),
	format(chars(H3), "POST /a2a/tasks/~s:cancel HTTP/1.1\r\nHost: 127.0.0.1\r\nA2A-Version: 1.0\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n", [Id2]),
	raw_shown(cancel_chunked, 3488, H3),
	assertz(released(c1)),
	assertz(released(c2)).

% Methods a path doesn't take, paths that aren't HTTP+JSON's, and the methods this agent doesn't serve.

routes :-
	show(get_cancel, get, 3488, "/a2a/tasks/x:cancel", [], none),
	show(post_list, post, 3488, "/a2a/tasks", [], "{}"),
	show(delete_send, delete, 3488, "/a2a/message:send", [], none),
	show(get_stream, get, 3488, "/a2a/message:stream", [], none),
	show(put_config, put, 3488, "/a2a/tasks/x/pushNotificationConfigs/p", [], "{}"),
	show(unknown_verb, post, 3488, "/a2a/tasks/x:frob", [], "{}"),
	forall(member(P, ["/a2a/foo", "/a2a/tasks/", "/a2a/tasks/x/y", "/a2a/message:send/x", "/a2a//message:send",
			"/a2a/tasks/x/pushNotificationConfigs/p/q", "/a2ab/message:send"]),
		(atom_chars(A, P), show(A, get, 3488, P, [], none))),
	show(create_config, post, 3488, "/a2a/tasks/x/pushNotificationConfigs", [], "{}"),
	show(list_configs, get, 3488, "/a2a/tasks/x/pushNotificationConfigs", [], none),
	show(get_config, get, 3488, "/a2a/tasks/x/pushNotificationConfigs/p", [], none),
	show(delete_config, delete, 3488, "/a2a/tasks/x/pushNotificationConfigs/p", [], none),
	show(extended_card, get, 3488, "/a2a/extendedAgentCard", [], none),
	head_shown(head_list, 3488, "/a2a/tasks"),
	head_shown(head_get, 3488, "/a2a/tasks/nope"),
	head_shown(head_subscribe, 3488, "/a2a/tasks/nope:subscribe"),
	show(jsonrpc_too, post, 3488, "/a2a", [],
		"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"GetTask\",\"params\":{\"id\":\"nope\"}}").

% Streams: the bare events, a subscription by GET and by POST, its keep-alive comments, and errors before it starts.

streams :-
	message("stream", [], M1),
	stream(post, 3488, "/a2a/message:stream", M1, stream),
	subscribe_answered(get, subscribe_get),
	subscribe_answered(post, subscribe_post),
	send(3488, [], "hold s3", ",\"configuration\":{\"returnImmediately\":true}", _, J3),
	task_ids(J3, Id3, _),
	until(state_is(3488, [], Id3, 'WORKING'), 200),
	format(chars(S3), "/a2a/tasks/~s:subscribe", [Id3]),
	retractall(first_event),
	thread_create(stream(get, 3488, S3, none, subscribe_held, true), T, []),
	until(first_event, 200),
	sleep(1.6),
	assertz(released(s3)),
	thread_join(T, _),
	stream(get, 3488, "/a2a/tasks/nope:subscribe", none, subscribe_unknown),
	task_ids(J3, Id3, _),
	stream(post, 3488, S3, none, subscribe_ended),
	stream(post, 3488, "/a2a/message:stream", "{\"message\":{}}", stream_bad),
	a2a:sse(user_output, result(rest, pairs([string("statusUpdate")-pairs([])]))),
	a2a:sse(user_output, error(rest, -32001, "Task not found")).

% A subscription to a task waiting for input stays open till the answer ends the task.

subscribe_answered(Method, Label) :-
	send(3488, [], "ask", [], _, J),
	task_ids(J, Id, _),
	format(chars(S), "/a2a/tasks/~s:subscribe", [Id]),
	retractall(first_event),
	thread_create(stream(Method, 3488, S, none, Label), T, []),
	until(first_event, 200),
	format(chars(X), ",\"taskId\":\"~s\"", [Id]),
	send(3488, [], "Bob", X, _, _),
	thread_join(T, _).

% Without a token a GET must name a loopback host or url(URL)'s, and with one any; POSTs are guarded by Origin; the
% token server's body limits; and max_tasks on 3491.

guards :-
	forall(member(H-L, ["evil.example"-host_evil, "localhost:3488"-host_localhost, "[::1]:3488"-host_ipv6,
			"LOCALHOST"-host_upper, "127.0.0.1"-host_ip]),
		(format(chars(R), "GET /a2a/tasks HTTP/1.1\r\nHost: ~s\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n", [H]),
			raw_shown(L, 3488, R))),
	raw_shown(no_host, 3488, "GET /a2a/tasks HTTP/1.0\r\nA2A-Version: 1.0\r\n\r\n"),
	raw_shown(card_any_host, 3488, "GET /.well-known/agent-card.json HTTP/1.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n"),
	message("echo hi", [], M),
	length(M, N),
	format(chars(R2), "POST /a2a/message:send HTTP/1.1\r\nHost: evil.example\r\nA2A-Version: 1.0\r\nContent-Length: ~d\r\nConnection: close\r\n\r\n~s", [N, M]),
	raw_shown(post_any_host, 3488, R2),
	show(origin_evil, get, 3488, "/a2a/tasks", ['Origin'='http://evil.example'], none),
	req(get, 3488, "/a2a/tasks", ['Origin'='http://localhost:8080'], none, C6, _),
	format("origin_local: ~w~n", [C6]),
	forall(member(H-L, ["agent.example:3491"-url_host, "AGENT.example"-url_host_upper, "agent.example.evil"-url_host_not]),
		(format(chars(R), "GET /tasks HTTP/1.1\r\nHost: ~s\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n", [H]),
			raw_shown(L, 3491, R))),
	show(no_token, get, 3489, "/a2a/tasks", [], none),
	show(bad_token, get, 3489, "/a2a/tasks", ['Authorization'='Bearer nope'], none),
	raw_shown(token_any_host, 3489,
		"GET /a2a/tasks HTTP/1.1\r\nHost: evil.example\r\nAuthorization: Bearer tok-a\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n"),
	length(Big, 2000),
	maplist(=(' '), Big),
	append(M, Big, MBig),
	show(too_large, post, 3489, "/a2a/message:send", ['Authorization'='Bearer tok-a'], MBig),
	format(chars(R3), "POST /a2a/message:send HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer tok-a\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n", []),
	raw_shown(send_without_length, 3489, R3),
	message("hold g1", ",\"configuration\":{\"returnImmediately\":true}", M4),
	req(post, 3491, "/message:send", [], M4, _, R4),
	once(phrase(json_chars(J4), R4)),
	task_ids(J4, Id4, _),
	until(state_at(3491, [], [], Id4, 'WORKING'), 200),
	message("echo busy", [], M5),
	show(busy, post, 3491, "/message:send", [], M5),
	assertz(released(g1)),
	until(state_at(3491, [], [], Id4, 'COMPLETED'), 200).

% Each caller sees its own tasks only.

callers :-
	send(3489, ['Authorization'='Bearer tok-a'], "echo mine", [], _, J1),
	task_ids(J1, Id, _),
	append("/a2a/tasks/", Id, G),
	show(own_task, get, 3489, G, ['Authorization'='Bearer tok-a'], none),
	show(other_callers_task, get, 3489, G, ['Authorization'='Bearer tok-b'], none),
	format(chars(C), "/a2a/tasks/~s:cancel", [Id]),
	show(other_callers_cancel, post, 3489, C, ['Authorization'='Bearer tok-b'], "{}"),
	show(list_a, get, 3489, "/a2a/tasks", ['Authorization'='Bearer tok-a'], none),
	show(list_b, get, 3489, "/a2a/tasks", ['Authorization'='Bearer tok-b'], none).

% A binding not served is not found, a path of '/' puts HTTP+JSON's paths at the root, and a path clients encode is
% matched decoded, a segment at a time.

bindings :-
	message("echo hi", [], M),
	show(jsonrpc_only_rest, post, 3490, "/a2a/message:send", [], M),
	show(jsonrpc_only_rpc, post, 3490, "/a2a", [],
		"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"GetTask\",\"params\":{\"id\":\"nope\"}}"),
	show(rest_only_rpc, post, 3489, "/a2a", ['Authorization'='Bearer tok-a'],
		"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"GetTask\",\"params\":{\"id\":\"nope\"}}"),
	show(root_rest, post, 3491, "/message:send", [], M),
	show(root_rpc, post, 3491, "/", [],
		"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"GetTask\",\"params\":{\"id\":\"nope\"}}"),
	show(encoded_path_rest, post, 3493, "/my%20ag%C3%A9/message:send", [], M),
	show(encoded_path_list, get, 3493, "/my%20ag%c3%a9/tasks", [], none),
	show(encoded_path_rpc, post, 3493, "/my%20ag%C3%A9", [],
		"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"GetTask\",\"params\":{\"id\":\"nope\"}}"),
	show(encoded_path_longer, get, 3493, "/my%20ag%C3%A9x/tasks", [], none),
	show(encoded_path_split, get, 3493, "/my%2Fag%C3%A9/tasks", [], none).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The calling side over HTTP+JSON, against the server on 3489, whose card lists no other binding

err(error(a2a_error(C, M), Ctx), T) :- !, format(chars(T), "a2a_error(~q, \"~s\") in ~q", [C, M, Ctx]).
err(E, T) :- format(chars(T), "~q", [E]).

try(Label, G) :-
	(	catch(G, E, (format("~w: raised ~q~n", [Label, E]), fail)) -> true
	;	format("~w: failed~n", [Label])
	).

reply_text(task(_, _, S, Info), T) :-
	(memberchk(message(Ps), Info), memberchk(text(X), Ps) -> true ; X = "-"),
	(memberchk(history(H), Info) -> length(H, N) ; N = 0),
	format(chars(T), "task ~w \"~s\", history ~d", [S, X, N]).
reply_text(message(Ps, _), T) :- (memberchk(text(X), Ps) -> true ; X = "-"), format(chars(T), "message \"~s\"", [X]).
reply_text(status(_, _, S, _), T) :- format(chars(T), "status ~w", [S]).
reply_text(artifact(_, _, artifact(_, N, Ps), Info), T) :-
	(memberchk(text(X), Ps) -> true ; X = "-"),
	format(chars(T), "artifact ~w \"~s\" ~w", [N, X, Info]).

client :-
	U = 'http://127.0.0.1:3489',
	Os = [token('tok-a')],
	try(card, (a2a_card(U, card(_, _, _, _, COs)), memberchk(interfaces(Is), COs),
		forall(member(interface(IU, IB, IV), Is), format("card: ~s ~s ~s~n", [IU, IB, IV])))),
	try(send, (a2a_send(U, "echo hello", R1, Os), reply_text(R1, T1), format("send: ~s~n", [T1]))),
	try(ask, (
		a2a_send(U, "ask", R2, Os), reply_text(R2, T2), format("ask: ~s~n", [T2]),
		R2 = task(Id, Ctx, _, _),
		a2a_get(U, Id, G, [history_length(0)|Os]), reply_text(G, TG), format("get: ~s~n", [TG]),
		a2a_send(U, "Bo", R3, [task(Id), context(Ctx), history_length(1)|Os]), reply_text(R3, T3),
		format("answer: ~s~n", [T3])
	)),
	try(unknown, (catch(a2a_get(U, "a/b c:d.é?x#y", _, Os), E, true), err(E, TE), format("unknown: ~s~n", [TE]))),
	try(empty_id, (catch(a2a_get(U, "", _, Os), E0, true), err(E0, TE0), format("empty id: ~s~n", [TE0]))),
	try(empty_id_cancel, (catch(a2a_cancel(U, "", _, Os), E1, true), err(E1, TE1), format("empty id cancel: ~s~n", [TE1]))),
	try(cancel, (
		a2a_send(U, "hold k1", task(Id4, _, _, _), [return_immediately(true)|Os]),
		until((a2a_get(U, Id4, task(_, _, working, _), Os)), 200),
		a2a_cancel(U, Id4, R4, Os), reply_text(R4, T4), format("cancel: ~s~n", [T4]),
		catch(a2a_cancel(U, Id4, _, Os), E5, true), err(E5, T5), format("cancel again: ~s~n", [T5]),
		assertz(released(k1))
	)),
	try(stream, a2a_stream(U, "stream", [Ev]>>(reply_text(Ev, T), format("event: ~s~n", [T])), Os)),
	try(stream_ask, a2a_stream(U, "ask", [Ev]>>(reply_text(Ev, T), format("event: ~s~n", [T])), Os)),
	try(no_token, (catch(a2a_send(U, "echo x", _, []), E6, true), err(E6, T6), format("no token: ~s~n", [T6]))),
	try(actor, (
		a2a_actor(U, P, Os),
		actor_call(P, "echo via actor", R7, 30), reply_text(R7, T7), format("actor: ~s~n", [T7]),
		actor_call(P, "ask", ask(Id8, Q8), 30), memberchk(text(Q), Q8), format("actor asks: ~s~n", [Q]),
		actor_call(P, answer(Id8, "Cy"), R8, 30), reply_text(R8, T8), format("actor answered: ~s~n", [T8]),
		gen_server_stop(P, true, 5)
	)),
	try(tool, (
		a2a_tool(U, tool(N, _, _, G9), Os),
		call(G9, pairs([string("message")-string("echo via tool")]), Out),
		format("tool ~w: ~s~n", [N, Out])
	)).

% Which interface the client takes: the first it speaks, in the card's order, as the request the stub saw shows.

choice :-
	forall(member(D, ["/restfirst", "/mixed", "/tenant"]), (
		retractall(seen(_, _)),
		format(atom(U), "http://127.0.0.1:3492~s", [D]),
		try(D, (a2a_send(U, "echo hi", R, []), reply_text(R, T), format("~s: ~s~n", [D, T]))),
		forall(seen(M, Uri), format("  ~w ~s~n", [M, Uri]))
	)),
	retractall(seen(_, _)),
	try(get_encoded, catch(a2a_get('http://127.0.0.1:3492/tenant', "a/b c:d.é?x#y~_-", _, [history_length(2)]), _, true)),
	forall(seen(M, Uri), format("  ~w ~s~n", [M, Uri])),
	retractall(seen(_, _)),
	try(cancel_encoded, catch(a2a_cancel('http://127.0.0.1:3492/restfirst', "x:y", _), _, true)),
	forall(seen(M, Uri), format("  ~w ~s~n", [M, Uri])).

% Errors over HTTP+JSON that the server never sends: by reason when A2A names it, else over HTTP.

client_errors :-
	U = 'http://127.0.0.1:3492/restfirst',
	forall(member(Cmd, ["unknown-reason", "plain-500", "not-json", "message"]),
		try(Cmd, (catch((a2a_send(U, Cmd, R, []), reply_text(R, T), format("~s: ~s~n", [Cmd, T])), E,
			(err(E, TE), format("~s: ~s~n", [Cmd, TE])))))),
	forall(member(Cmd, ["err-event", "err-code", "err-nocode", "err-empty", "err-name", "pre-error", "whole"]),
		try(Cmd, (catch(a2a_stream(U, Cmd, [Ev]>>(reply_text(Ev, T), format("~s event: ~s~n", [Cmd, T])), []),
			E, (err(E, TE), format("~s: ~s~n", [Cmd, TE])))))).
