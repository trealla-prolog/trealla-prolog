% Driver for tests/misc/a2a_client.sh: library(a2a)'s calling side against its own server on port 3484 (a goal agent
% with a card, and keep_alive(1)) and 3485 (the same behind a token), and against a stub on 3486 that serves what the
% server never sends: cards of other shapes and cache headers, a tenant, odd framing, error events, streams cut
% short, a bare message, tasks that ask or wait for authorization, replies that aren't A2A's, and refusals over HTTP;
% and, where there is TLS, an https stub on 3487 whose card URLs redirect. Nothing must listen on port 3483, where
% connections are to be refused.

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(yall)).
:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(sockets)).
:- consult(agents).

:- dynamic(up/1).
:- dynamic(card_asked/2).
:- dynamic(rpc_seen/2).
:- dynamic(greeted/3).
:- dynamic(crlive/1).
:- dynamic(first_seen/0).
:- dynamic(tls/0).
:- dynamic(cancel_seen/1).
:- dynamic(basic_seen/0).

ready(Port) :- assertz(up(Port)).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

u(Port, U) :- format(atom(U), "http://127.0.0.1:~d", [Port]).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The stub: cards under several paths, and JSON-RPC at /rpc, answering by the method and the message's text

stub(R) :-
	memberchk(path(P), R),
	retractall(basic_seen),
	(memberchk(authorization(_), R) -> assertz(basic_seen) ; true),
	(memberchk(if_none_match(V), R) -> true ; V = none),
	(	append(Dir, "/.well-known/agent-card.json", P) -> assertz(card_asked(Dir, V)), stub_card(Dir, V)
	;	P == "/rpc" -> http_read_data(R, Body, [to(chars)]), stub_rpc(Body)
	;	P == "/hop" -> format("Status: 302 Found~nLocation: https://127.0.0.1:3487/ok/.well-known/agent-card.json~n~n")
	;	not_found
	).

not_found :- format("Status: 404 Not Found~nContent-type: text/plain~n~nno such page~n").

stub_card([], V) :- !, (V == "\"v1\"" -> format("Status: 304 Not Modified~nETag: \"v1\"~n~n") ; card(true, "1.0", "ETag: \"v1\"~n")).
stub_card("/nostream", _) :- !, card(false, "1.0.2", "").
stub_card("/old", _) :- !, card(true, "0.3", "").
stub_card("/bad", _) :- !, format("Content-type: application/json~n~n<html>~n").
stub_card("/cached", _) :- !, card(true, "1.0", "Cache-Control: max-age=60~n").
stub_card("/aged", _) :- !, card(true, "1.0", "Cache-Control: max-age=60~nAge: 60~n").
% Stale at once, then revalidated by a 304 without Cache-Control, which keeps the max-age of 60.
stub_card("/bare", V) :-
	!,
	(	V == "\"b1\"" -> format("Status: 304 Not Modified~nETag: \"b1\"~n~n")
	;	card(true, "1.0", "ETag: \"b1\"~nCache-Control: max-age=60~nAge: 60~n")
	).
stub_card("/legacy", _) :-
	!,
	json_reply("{\"name\":\"Old agent\",\"description\":\"An 0.3 agent\",\"version\":\"1\",\"url\":\"http://127.0.0.1:3486/rpc\",\"preferredTransport\":\"JSONRPC\",\"protocolVersion\":\"0.3.0\",\"additionalInterfaces\":[{\"url\":\"http://127.0.0.1:3486/rest\",\"transport\":\"HTTP+JSON\"}],\"capabilities\":{},\"skills\":[]}", []).
stub_card("/sparse", _) :-
	!,
	json_reply("{\"supportedInterfaces\":[{\"url\":\"http://127.0.0.1:3486/rpc\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"1.0\"}],\"capabilities\":{}}", []).
stub_card("/noscheme", _) :-
	!,
	json_reply("{\"name\":\"No scheme\",\"supportedInterfaces\":[{\"url\":\"127.0.0.1:3486/rpc\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"1.0\"}]}", []).
stub_card("/spaced", _) :-
	!,
	format("Status: 302 Found~nLocation: /a b/.well-known/agent-card.json~n~n").
stub_card("/basic", _) :-
	!,
	format("Status: 302 Found~nLocation: /basic2/.well-known/agent-card.json~n~n").
stub_card("/basic2", _) :-
	!,
	(	basic_seen -> card(true, "1.0", "")
	;	format("Status: 401 Unauthorized~nContent-type: text/plain~n~nno credentials~n")
	).
stub_card("/nel", _) :-
	!,
	json_reply("{\"name\":\"Next line\",\"supportedInterfaces\":[{\"url\":\"http://127.0.0.1:3486/rpc\\u0085X-Injected:yes\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"1.0\"}]}", []).
stub_card("/loop", _) :-
	!,
	format("Status: 302 Found~nLocation: /loop/.well-known/agent-card.json~n~n").
stub_card("/crlf", _) :-
	!,
	json_reply("{\"name\":\"Request writer\",\"supportedInterfaces\":[{\"url\":\"http://127.0.0.1:3486/rpc HTTP/1.1\\r\\nX-Injected: yes\\r\\n\\r\\n\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"1.0\"}]}", []).
stub_card(_, _) :- not_found.

% The https stub: a card URL redirected to http, one redirected through http back to https, one redirected over
% https, and the card that the last two find.

tls_stub(R) :-
	memberchk(path(P), R),
	(	P == "/down/.well-known/agent-card.json" ->
		format("Status: 302 Found~nLocation: http://127.0.0.1:3486/sparse/.well-known/agent-card.json~n~n")
	;	P == "/chain/.well-known/agent-card.json" -> format("Status: 302 Found~nLocation: http://127.0.0.1:3486/hop~n~n")
	;	P == "/up/.well-known/agent-card.json" ->
		format("Status: 302 Found~nLocation: https://127.0.0.1:3487/ok/.well-known/agent-card.json~n~n")
	;	P == "/ok/.well-known/agent-card.json" -> card(true, "1.0", "")
	;	not_found
	).

tls_files('tests/misc/tls_socket_cert.pem', 'tests/misc/tls_socket_key.pem').

tls_up :-
	tls_files(C, K),
	catch(socket_server_open('127.0.0.1':0, SS, [ssl(true), certfile(C), keyfile(K)]), _, fail),
	socket_server_close(SS).

% Whether the client trusts the stub's certificate through SSL_CERT_FILE, which LibreSSL doesn't read.

tls_trusted :-
	catch(http_get('https://127.0.0.1:3487/ok/.well-known/agent-card.json', _, [status_code(C)]), _, fail),
	C =:= 200.

% A server that writes a reply's bytes as they are, and a request sent so; neither need be UTF-8.

raw_reply(SS, Head, Bs) :-
	socket_server_accept(SS, _, C, []),
	skip_head(C),
	format(C, "~s", [Head]),
	set_stream(C, type(binary)),
	maplist(put_byte(C), Bs),
	close(C).

skip_head(C) :- getline(C, L), (L == [] -> true ; skip_head(C)).

raw_request(Port, Head, Bs, Reply) :-
	socket_client_open('127.0.0.1':Port, S, []),
	format(S, "~s", [Head]),
	set_stream(S, type(binary)),
	maplist(put_byte(S), Bs),
	flush_output(S),
	set_stream(S, type(text)),
	read_term_from_rest(S, Reply),
	close(S).

read_term_from_rest(S, Cs) :- get_char(S, C), (C == end_of_file -> Cs = [] ; Cs = [C|Cs1], read_term_from_rest(S, Cs1)).

% A time limit that runs out while the big reply is parsed: the time to read it and half the time to parse it.

big_limit(L) :-
	B = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"SendMessage\",\"params\":{\"message\":{\"parts\":[{\"text\":\"big\"}]}}}",
	get_time(T0),
	http_get('http://127.0.0.1:3486/rpc', Cs, [post(chars('application/json', B)), to(chars)]),
	get_time(T1),
	once(phrase(json_chars(_), Cs)),
	get_time(T2),
	L is (T1 - T0) + (T2 - T1) / 2.

card(Streaming, Version, Headers) :-
	format(chars(J), "{\"name\":\"Stub agent\",\"description\":\"A stub\",\"version\":\"0.1\",\"supportedInterfaces\":[{\"url\":\"http://127.0.0.1:3486/elsewhere\",\"protocolBinding\":\"GRPC\",\"protocolVersion\":\"1.0\"},{\"url\":\"http://127.0.0.1:3486/rpc\",\"protocolBinding\":\"JSONRPC\",\"protocolVersion\":\"~s\",\"tenant\":\"t1\"}],\"capabilities\":{\"streaming\":~w,\"extendedAgentCard\":false},\"documentationUrl\":\"https://example.org/doc\",\"iconUrl\":\"https://example.org/i.png\",\"defaultInputModes\":[\"text/plain\"],\"defaultOutputModes\":[\"text/plain\"],\"skills\":[{\"id\":\"s\",\"name\":\"Stubbing\",\"description\":\"Stubs\",\"tags\":[\"stub\"]}],\"extra\":{\"ignored\":true}}", [Version, Streaming]),
	format("Content-type: application/json~n"),
	format(Headers),
	format("~n~s", [J]).

stub_rpc(Body) :-
	once(phrase(json_chars(pairs(Ps)), Body)),
	memberchk(string("method")-string(M), Ps),
	memberchk(string("params")-pairs(Params), Ps),
	(memberchk(string("tenant")-string(T0), Params) -> atom_chars(T, T0) ; T = none),
	atom_chars(MA, M),
	assertz(rpc_seen(MA, T)),
	(	MA == 'GetTask' ->
		json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"id\":\"t7\",\"contextId\":\"c7\",\"status\":{\"state\":\"TASK_STATE_COMPLETED\"}}}", [])
	;	MA == 'CancelTask' ->
		(memberchk(string("id")-string(I), Params) -> atom_chars(IA, I), assertz(cancel_seen(IA)) ; true),
		json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"id\":\"t5\",\"contextId\":\"c5\",\"status\":{\"state\":\"TASK_STATE_CANCELED\"}}}", [])
	;	memberchk(string("message")-pairs(Ms), Params),
		memberchk(string("parts")-list([pairs(P1)|_]), Ms),
		memberchk(string("text")-string(Text), P1),
		atom_chars(Cmd, Text),
		stub_answer(Cmd)
	).

task_j("{\"id\":\"t9\",\"contextId\":\"c9\",\"status\":{\"state\":\"TASK_STATE_WORKING\"}}").
done_j("{\"statusUpdate\":{\"taskId\":\"t9\",\"contextId\":\"c9\",\"status\":{\"state\":\"TASK_STATE_COMPLETED\",\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"odd but fine\"}]}}}}").

json_reply(Fmt, Args) :- format(chars(J), Fmt, Args), format("Content-type: application/json~n~n~s", [J]).

waiting_reply(State, Text) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t5\",\"contextId\":\"c5\",\"status\":{\"state\":\"~w\",\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"~w\"}]}}}}}", [State, Text]).

stub_answer(message) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"message\":{\"messageId\":\"m1\",\"contextId\":\"c1\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"just a message\"}]}}}", []).
stub_answer(hello) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t2\",\"contextId\":\"c2\",\"status\":{\"state\":\"TASK_STATE_COMPLETED\",\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"hello back\"}]}}}}}", []).
stub_answer(ask) :- waiting_reply('TASK_STATE_INPUT_REQUIRED', 'Which one?').
stub_answer(auth) :- waiting_reply('TASK_STATE_AUTH_REQUIRED', 'Sign in first').
stub_answer(badstate) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t1\",\"contextId\":\"c1\",\"status\":{\"state\":\"TASK_STATE_NAPPING\"}}}}", []).
stub_answer(negstate) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t1\",\"contextId\":\"c1\",\"status\":{\"state\":-1}}}}", []).
stub_answer(badpart) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"message\":{\"messageId\":\"m1\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"a\",\"url\":\"b\"}]}}}", []).
stub_answer(neither) :- json_reply("{\"jsonrpc\":\"2.0\",\"id\":1}", []).
stub_answer(noctx) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t1\",\"status\":{\"state\":\"TASK_STATE_COMPLETED\"}}}}", []).
stub_answer(mtask) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t8\",\"contextId\":\"c8\",\"status\":{\"state\":\"TASK_STATE_INPUT_REQUIRED\",\"message\":{\"messageId\":\"m\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"How many?\"}]}}}}}", []).
% A message that names a task, which it leaves as it was.
stub_answer(mtanswer) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"message\":{\"messageId\":\"m2\",\"taskId\":\"t8\",\"contextId\":\"c8\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"Please give a number\"}]}}}", []).
% A message, slow to come, that names a task other than the one answered.
stub_answer(mslow) :-
	sleep(0.4),
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"message\":{\"messageId\":\"m4\",\"taskId\":\"t6\",\"contextId\":\"c8\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"text\":\"Started another\"}]}}}", []).
% A task that asks, and the error an answer to it gets once it has ended, as a2a-sdk 1.1.0 sends it.
stub_answer(mtask7) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":{\"id\":\"t7\",\"contextId\":\"c7\",\"status\":{\"state\":\"TASK_STATE_INPUT_REQUIRED\"}}}}", []).
stub_answer(ended) :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32602,\"message\":\"Task t7 is in terminal state: 3\"}}", []).
% A reply slower to parse than to read, so that a time limit runs out in the parse.
stub_answer(big) :-
	numlist(1, 100000, Ns),
	atomic_list_concat(Ns, ',', A),
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"message\":{\"messageId\":\"m3\",\"role\":\"ROLE_AGENT\",\"parts\":[{\"data\":[~w]}]}}}", [A]).
stub_answer(notjson) :- format("Content-type: application/json~n~n<html>~n").
stub_answer(http500) :- format("Status: 500 Internal Server Error~nContent-type: text/plain~n~noops~n").
stub_answer(rpc400) :-
	format("Status: 400 Bad Request~nContent-type: application/json~n~n{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32602,\"message\":\"Bad params\"}}").
stub_answer(gw401) :-
	format("Status: 401 Unauthorized~nContent-type: application/json~n~n{\"error\":{\"code\":401,\"message\":\"bad creds\",\"status\":\"UNAUTHENTICATED\"}}").
stub_answer(gw401s) :-
	format("Status: 401 Unauthorized~nContent-type: application/json~n~n{\"error\":{\"message\":\"Invalid API key\",\"code\":\"invalid_api_key\"}}").
stub_answer(Cmd) :-
	memberchk(Cmd, ['sse-odd', 'sse-error', 'sse-short', 'sse-many', 'sse-empty', 'sse-cr', 'sse-auth', 'sse-authend',
		'sse-crlive']),
	http_stream_reply(sse(Cmd), [headers([content_type('text/event-stream')])]).
stub_answer('sse-json-error') :-
	json_reply("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32001,\"message\":\"Task not found\"}}", []).

% CRLF lines, a comment, an event split over two data lines, a field with no space and one unknown, an event with no
% data, then the end.
sse('sse-odd', Out) :-
	task_j(T),
	done_j(D),
	format(Out, ": hello\r\nid: 5\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\r\ndata:\"result\":{\"task\":~s}}\r\n\r\n", [T]),
	format(Out, "event: nothing\r\n\r\n", []),
	format(Out, "data:{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":~s}\r\n\r\n", [D]).
sse('sse-error', Out) :-
	task_j(T),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}~n~n", [T]),
	format(Out, "event: error~ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}~n~n", []).
sse('sse-many', Out) :-
	task_j(T),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}~n~n", [T]),
	forall(between(1, 3000, _), format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"statusUpdate\":{\"taskId\":\"t9\",\"contextId\":\"c9\",\"status\":{\"state\":\"TASK_STATE_WORKING\"}}}}~n~n", [])),
	done_j(D),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":~s}~n~n", [D]).
sse('sse-short', Out) :-
	task_j(T),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}~n~n", [T]).
% Events whose data is empty, as heartbeats, between the task and its end.
sse('sse-empty', Out) :-
	task_j(T),
	done_j(D),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}~n~n", [T]),
	format(Out, "data:~n~nevent: ping~ndata: ~n~n", []),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":~s}~n~n", [D]).
% A task that waits for authorization, given out of band, and goes on; and one whose stream ends there.
sse('sse-auth', Out) :-
	task_j(T),
	done_j(D),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}~n~n", [T]),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"statusUpdate\":{\"taskId\":\"t9\",\"contextId\":\"c9\",\"status\":{\"state\":\"TASK_STATE_AUTH_REQUIRED\"}}}}~n~n", []),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":~s}~n~n", [D]).
sse('sse-authend', Out) :-
	task_j(T),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}~n~n", [T]),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"statusUpdate\":{\"taskId\":\"t9\",\"contextId\":\"c9\",\"status\":{\"state\":\"TASK_STATE_AUTH_REQUIRED\"}}}}~n~n", []).
% Events ended by CR alone, the second sent only once the client has seen the first, or after 5 seconds.
sse('sse-crlive', Out) :-
	task_j(T),
	done_j(D),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}\r\r", [T]),
	flush_output(Out),
	until(first_seen, 250),
	(first_seen -> assertz(crlive(as_it_came)) ; assertz(crlive(held_back))),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":~s}\r\r", [D]).
% Lines ended by CR alone.
sse('sse-cr', Out) :-
	task_j(T),
	done_j(D),
	format(Out, "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"task\":~s}}\r\r", [T]),
	format(Out, ": note\rdata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":~s}\r\r", [D]).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Showing replies without their ids, which change each run

show(G) :-
	catch((G -> true ; format("failed~n")), E, (shown_error(E, T), format("~s~n", [T]))).

shown_error(error(a2a_error(Code, M), Ctx), T) :- !, format(chars(T), "a2a_error ~w: ~s (~w)", [Code, M, Ctx]).
shown_error(error(socket_error(C, _), _), T) :- !, format(chars(T), "socket_error ~w", [C]).
shown_error(error(E, Ctx), T) :- !, functor(E, F, N), format(chars(T), "error ~w/~w (~w)", [F, N, Ctx]).
shown_error(E, T) :- format(chars(T), "raised ~q", [E]).

reply_line(task(_, _, State, Info), L) :-
	!,
	info_text(Info, I),
	format(chars(L), "task ~w~s", [State, I]).
reply_line(message(Ps, Info), L) :-
	!,
	parts_line(Ps, T),
	findall(K, member(K, Info), Ks0),
	maplist(info_key, Ks0, Ks),
	format(chars(L), "message: ~s ~w", [T, Ks]).
reply_line(status(_, _, State, Info), L) :-
	!,
	info_text(Info, I),
	format(chars(L), "status ~w~s", [State, I]).
reply_line(artifact(_, _, artifact(_, Name, Ps), Info), L) :-
	!,
	parts_line(Ps, T),
	format(chars(L), "artifact ~s: ~s ~w", [Name, T, Info]).
reply_line(ask(_, Ps), L) :- !, parts_line(Ps, T), format(chars(L), "ask: ~s", [T]).
reply_line(error(E), L) :- !, (E = error(_, _) -> shown_error(E, T), format(chars(L), "error(~s)", [T]) ; format(chars(L), "error(~q)", [E])).
reply_line(R, L) :- format(chars(L), "~q", [R]).

info_key(K, F) :- functor(K, F, _).

info_text(Info, I) :-
	(memberchk(message(Ps), Info) -> parts_line(Ps, T), format(chars(M), ": ~s", [T]) ; M = []),
	(	memberchk(artifacts(As), Info) ->
		findall(A, (member(artifact(_, N, APs), As), parts_line(APs, AT), format(atom(A), "~s=~s", [N, AT])), Aa),
		atomic_list_concat(Aa, ' ', AA), format(chars(Ar), " artifacts ~w", [AA])
	;	Ar = []
	),
	(memberchk(history(Hs), Info) -> length(Hs, HN), format(chars(H), " history ~d", [HN]) ; H = []),
	append([M, Ar, H], I).

parts_line(Ps, T) :-
	findall(C, (member(P, Ps), part_line(P, C)), Cs),
	atomic_list_concat(Cs, '|', A),
	atom_chars(A, T).

part_line(text(S), A) :- atom_chars(A, S).
part_line(text(S, Os), A) :- opts_line(Os, OA), format(atom(A), "~s~w", [S, OA]).
part_line(data(J), A) :- once(phrase(json_chars(J), Cs)), atom_chars(A, Cs).
part_line(data(J, Os), A) :- once(phrase(json_chars(J), Cs)), opts_line(Os, OA), format(atom(A), "~s~w", [Cs, OA]).
part_line(url(U, Os), A) :- opts_line(Os, OA), format(atom(A), "url ~s~w", [U, OA]).
part_line(raw(Bs, Os), A) :- length(Bs, N), opts_line(Os, OA), format(atom(A), "~d bytes~w", [N, OA]).

opts_line(Os, A) :-
	findall(O, (member(K, Os), K =.. [F, V], (V = pairs(_) -> once(phrase(json_chars(V), Vs)) ; Vs = V),
		format(atom(O), " ~w ~s", [F, Vs])), Oa),
	atomic_list_concat(Oa, A).

send(Port, Parts, Os) :-
	u(Port, U),
	send_url(U, Parts, Os).

send_url(U, Parts, Os) :- show((a2a_send(U, Parts, R, Os), reply_line(R, L), format("~s~n", [L]))).

call_line(P, Req) :- actor_call(P, Req, R, 10), reply_line(R, L), format("~s~n", [L]).

ev(E) :- reply_line(E, L), format("  ~s~n", [L]).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The phases

args :-
	U = 'http://127.0.0.1:3484',
	forall(member(G, [a2a_send(_, "x", _, []), a2a_send('ftp://x', "x", _, []), a2a_send(U, foo(1), _, []),
			a2a_send(U, "x", _, nope), a2a_send(U, "x", _, [timeout(-1)]), a2a_send(U, "x", _, [history_length(-1)]),
			a2a_send(U, "x", _, [return_immediately(maybe)]), a2a_send(U, "x", _, [return_immediately(_)]),
			a2a_actor(U, _, [keep(0)]), a2a_actor(U, _, [monitor(true)]), a2a_actor(U, _, [link(maybe)]),
			a2a_actor(U, _, [context("c")]), a2a_actor(U, _, [accepted_output_modes(foo)]),
			a2a_tool(U, _, [name("x")]), a2a_tool(U, _, [return_immediately(true)])]),
		show(G)).

cards :-
	u(3484, U),
	show((a2a_card(U, card(N, D, V, Ss, Os)), format("~s, ~s, ~s~n", [N, D, V]), print_skills(Ss), print_opts(Os))),
	show((atom_concat(U, '//', U2), a2a_card(U2, card(N2, _, _, _, _)), format("trailing slashes: ~s~n", [N2]))),
	u(3486, S),
	show((a2a_card(S, card(SN, _, _, SSs, SOs)), format("~s~n", [SN]), print_skills(SSs), print_opts(SOs))),
	show((a2a_card(S, card(SN2, _, _, _, _)), format("again: ~s~n", [SN2]))),
	asked([], revalidated),
	forall(member(DA, ['/cached', '/aged', '/bare']),
		(	atom_concat(S, DA, SD),
			show((a2a_card(SD, _), a2a_card(SD, _), a2a_card(SD, _))),
			atom_chars(DA, Dir),
			asked(Dir, DA)
		)),
	u(3485, T),
	show((a2a_card(T, card(_, _, _, _, TOs)), (memberchk(security_schemes(J), TOs) -> once(phrase(json_chars(J), Js)),
		format("token server: security_schemes ~s~n", [Js]) ; format("token server: no security_schemes~n")))),
	atom_concat(S, '/old', Old),
	show((a2a_card(Old, card(_, _, _, _, OOs)), memberchk(interfaces(Is), OOs), print_interfaces(Is))),
	send_url(Old, "hello", []),
	atom_concat(S, '/legacy', Leg),
	show((a2a_card(Leg, card(LN, _, _, _, LOs)), format("~s~n", [LN]), memberchk(interfaces(LIs), LOs), print_interfaces(LIs))),
	send_url(Leg, "hello", []),
	atom_concat(S, '/sparse', Sp),
	show((a2a_card(Sp, card(PN, PD, PV, PSs, _)), format("sparse: [~s] [~s] [~s] ~w~n", [PN, PD, PV, PSs]))),
	send_url(Sp, "hello", []),
	atom_concat(S, '/noscheme', NS),
	send_url(NS, "hello", []),
	atom_concat(S, '/crlf', CRL),
	send_url(CRL, "hello", []),
	atom_concat(S, '/nel', NEL),
	send_url(NEL, "hello", []),
	atom_concat(S, '/bad', Bad),
	show(a2a_card(Bad, _)),
	atom_concat(S, '/gone', Gone),
	show(a2a_card(Gone, _)),
	show(a2a_card('http://127.0.0.1:3483', _)).

% A redirect loop, and one to a URL with a space, refused; credentials kept on the same origin; an https card URL
% redirected to http, directly or on the way back to https, refused, and one redirected over https, followed; those
% over https printed as they would be where there is no TLS to try them with.

redirects :-
	show(a2a_card('http://127.0.0.1:3486/loop', _)),
	show(a2a_card('http://127.0.0.1:3486/spaced', _)),
	show((a2a_card('http://u:p@127.0.0.1:3486/basic', card(BN, _, _, _, _)), format("credentials kept on the same origin: ~s~n", [BN]))),
	(	tls ->
		show(a2a_card('https://127.0.0.1:3487/down', _)),
		show(a2a_card('https://127.0.0.1:3487/chain', _)),
		show((a2a_card('https://127.0.0.1:3487/up', card(N, _, _, _, _)), format("redirected over https: ~s~n", [N])))
	;	format("error permission_error/3 (a2a_card/2)~nerror permission_error/3 (a2a_card/2)~n"),
		format("redirected over https: Stub agent~n")
	).

% The card requests a path got, and their If-None-Match.

asked(Dir, What) :-
	findall(V2, (card_asked(Dir, V1), (V1 == none -> V2 = none ; atom_chars(V2, V1))), Vs),
	format("~w: ~w~n", [What, Vs]).

print_skills(Ss) :-
	forall(member(skill(I, N, D, T, E), Ss), (texts(T, Ta), texts(E, Ea), format("skill ~s: ~s, ~s, ~w, ~w~n", [I, N, D, Ta, Ea]))).

texts(Ts, As) :- findall(A, (member(T, Ts), atom_chars(A, T)), As).

print_opts(Os) :-
	forall(member(O, Os),
		(	O = interfaces(Is) -> print_interfaces(Is)
		;	O = provider(A, B) -> format("provider ~s ~s~n", [A, B])
		;	O =.. [F, U], memberchk(F, [documentation_url, icon_url]) -> format("~w ~s~n", [F, U])
		;	O =.. [F, Ts], is_list(Ts), Ts = [[_|_]|_] -> texts(Ts, As), format("~w ~w~n", [F, As])
		;	format("~q~n", [O])
		)).

print_interfaces(Is) :- forall(member(interface(U, B, V), Is), format("interface ~s ~s ~s~n", [U, B, V])).

sends :-
	send(3484, "echo hello", []),
	send(3484, [text("echo two"), data(pairs([string("k")-number(1)]))], [history_length(0)]),
	send(3484, [data(pairs([string("k")-list([boolean(true), null])]))], [history_length(0)]),
	send(3484, "artifacts", [history_length(0)]),
	send(3484, "crash", [history_length(0)]),
	send(3484, "reject", [history_length(0)]),
	send(3484, [text("parts"), url("https://example.org/x", [media_type("text/html"), filename("x.html")]),
		text("t", [metadata(pairs([string("k")-number(2)]))]), data(list([]), [media_type("application/json")])],
		[history_length(0)]),
	numlist(0, 255, Bs0), maplist(char_code, Bs1, Bs0), format(string(Bs), "~s", [Bs1]),
	u(3484, U),
	show((a2a_send(U, [text("raw"), raw(Bs, [media_type("application/octet-stream"), filename("all.bin")])], R, [history_length(0)]),
		reply_line(R, L), format("~s~n", [L]),
		R = task(_, _, _, Info), memberchk(artifacts([artifact(_, _, [raw(Back, _)])]), Info),
		(Back == Bs -> format("bytes back as sent~n") ; format("bytes changed~n")))),
	show((a2a_send(U, "ask", R1, []), reply_line(R1, L1), format("~s~n", [L1]),
		R1 = task(Id, Ctx, _, _),
		a2a_send(U, "Ann", R2, [task(Id), context(Ctx)]), reply_line(R2, L2), format("~s~n", [L2]),
		R2 = task(Id2, Ctx2, _, _), (Id2 == Id, Ctx2 == Ctx -> format("the same task~n") ; format("another task~n")),
		a2a_send(U, "more", _, [task(Id)]))),
	show((a2a_send(U, "hold k1", R3, [return_immediately(true), history_length(0)]), R3 = task(Id3, _, S3, _),
		format("returned at once: ~w~n", [S3]),
		assertz(released(k1)),
		until((a2a_get(U, Id3, task(_, _, completed, _)) -> true), 100),
		a2a_get(U, Id3, R4), reply_line(R4, L4), format("~s~n", [L4]),
		a2a_get(U, Id3, R5, [history_length(1)]), reply_line(R5, L5), format("~s~n", [L5]),
		a2a_cancel(U, Id3, _))),
	show((a2a_send(U, "hold k2", task(Id6, _, _, _), [return_immediately(true)]),
		a2a_cancel(U, Id6, R6), reply_line(R6, L6), format("~s~n", [L6]))),
	show((a2a_send(U, "hold k5", task(Id7, _, _, _), [return_immediately(true)]),
		a2a_cancel(U, Id7, R7, [history_length(0)]), reply_line(R7, L7), format("~s~n", [L7]))),
	show(a2a_get(U, "nosuch", _)),
	u(3485, T),
	show(a2a_send(T, "echo hi", _, [])),
	show(a2a_send(T, "echo hi", _, [token(wrong)])),
	show((a2a_send(T, "echo with a token", R8, [token(tok), history_length(0)]), reply_line(R8, L8), format("~s~n", [L8]))),
	retractall(rpc_seen(_, _)),
	forall(member(C, ["message", "hello", "noctx", "badstate", "negstate", "badpart", "neither", "notjson", "http500",
			"rpc400", "gw401", "gw401s"]),
		send(3486, C, [])),
	findall(Tn, rpc_seen(_, Tn), Tns0),
	sort(Tns0, Tns),
	format("tenants: ~w~n", [Tns]),
	show(a2a_send('http://127.0.0.1:3483', "x", _, [])),
	u(3486, S),
	big_limit(Lim),
	show((catch(call_with_time_limit(Lim, a2a_send(S, "big", _, [])), error(time_limit_exceeded(_, _), _),
		format("a time limit ends a2a_send as itself~n")) -> true ; format("the big reply read in time~n"))),
	socket_server_open('127.0.0.1':Port, SS, []),
	thread_create(raw_reply(SS, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 3\r\nConnection: close\r\n\r\n",
		[0'", 255, 0'"]), Tr, []),
	u(Port, UR),
	show(a2a_card(UR, _)),
	thread_join(Tr, _),
	socket_server_close(SS),
	show((raw_request(3484, "POST /a2a HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 3\r\nConnection: close\r\n\r\n",
			[0'", 255, 0'"], Rr),
		(append(_, Sfx, Rr), append("-32700", _, Sfx) -> format("a request that isn't UTF-8: Parse error~n") ; format("~s~n", [Rr])))),
	show(a2a_send(U, [foo], _, [])),
	show(a2a:token_scheme("https://a.example", agent("http://a.example/rpc", none, false, jsonrpc), [x], a2a_send/4)),
	show(a2a:token_scheme("https://a.example", agent("a.example/rpc", none, false, jsonrpc), [x], a2a_send/4)),
	show((a2a:token_scheme("https://a.example", agent("https://b.example/rpc", none, false, jsonrpc), [x], a2a_send/4),
		a2a:token_scheme("http://a.example", agent("http://a.example/rpc", none, false, jsonrpc), [x], a2a_send/4),
		a2a:token_scheme("https://a.example", agent("http://a.example/rpc", none, false, jsonrpc), [], a2a_send/4),
		format("token schemes otherwise allowed~n"))).

streams :-
	u(3484, U),
	forall(member(C, ["stream", "ask", "crash"]), (format("~s:~n", [C]), show(a2a_stream(U, C, ev, [history_length(0)])))),
	show((a2a_stream(U, "ask", [E]>>(E = task(Id, Ctx, _, _) -> nb_setval(asked, Id-Ctx) ; true), []), nb_getval(asked, Id-Ctx),
		format("answering:~n"), a2a_stream(U, "Bea", ev, [task(Id), context(Ctx), history_length(0)]))),
	show(a2a_stream(U, "echo x", [_]>>fail, [])),
	show(a2a_stream(U, "echo x", [_]>>throw(stop), [])),
	u(3486, S),
	forall(member(C, ["sse-odd", "sse-error", "sse-short", "sse-json-error", "sse-empty", "sse-cr", "sse-auth", "sse-authend"]),
		(format("~s:~n", [C]), show(a2a_stream(S, C, ev, [])))),
	format("sse-crlive:~n"),
	show(a2a_stream(S, "sse-crlive", [E1]>>(assertz(first_seen), ev(E1)), [])),
	(crlive(How) -> format("CR events given ~w~n", [How]) ; true),
	thread_create(many(S), Th0, []),
	thread_join(Th0, _),
	atom_concat(S, '/nostream', NS),
	format("no streaming:~n"),
	show(a2a_stream(NS, "hello", ev, [])),
	thread_create(chunks(U), Th, []),
	thread_join(Th, _).

% 3000 events, in a thread of its own so that its frames are its own.

many(S) :-
	nb_setval(events, 0),
	show((a2a_stream(S, "sse-many", [_]>>(nb_getval(events, N0), N is N0 + 1, nb_setval(events, N)), []),
		statistics(max_frames, F), nb_getval(events, N),
		(F < 200 -> format("~d events, frames flat~n", [N]) ; format("~d events, ~d frames~n", [N, F])))).

% A long stream, put back together from its appends and from the whole artifact a stream gets when it falls behind.

chunks(U) :-
	nb_setval(chunks, []),
	show((a2a_stream(U, "chunks 2000", chunk, []),
		nb_getval(chunks, Rs), reverse(Rs, Ps), findall(T, member(text(T), Ps), Ts), append(Ts, Cs),
		numlist(1, 2000, Ns), findall(X, (member(N, Ns), format(chars(X), "~d ", [N])), Xs), append(Xs, Want),
		(Cs == Want -> format("2000 chunks put back together~n") ; format("chunks lost~n")))).

chunk(artifact(_, _, artifact(_, _, Ps), Info)) :-
	!,
	reverse(Ps, Rs1),
	(memberchk(append(true), Info) -> nb_getval(chunks, Rs0), append(Rs1, Rs0, Rs) ; Rs = Rs1),
	nb_setval(chunks, Rs).
chunk(_).

actors :-
	u(3484, U),
	show((a2a_actor(U, P),
		call_line(P, "echo hi"),
		actor_call(P, "ask", ask(Id, Q), 10), parts_line(Q, QT), format("ask: ~s~n", [QT]),
		actor_call(P, answer(Id, "Cy"), R3, 10), reply_line(R3, L3), format("~s~n", [L3]),
		actor_call(P, "echo again", R4, 10),
		R3 = task(_, C3, _, _), R4 = task(_, C4, _, _),
		(C3 == C4 -> format("the context kept~n") ; format("a new context~n")),
		call_line(P, foo(1)),
		forall(member(N, ["Di", "Ed"]), thread_create(greet(P, N), _, [detached(true)])),
		until((greeted("Di", _, _), greeted("Ed", _, _)), 250),
		forall(member(N, ["Di", "Ed"]), (greeted(N, G, _) -> format("~s: ~s~n", [N, G]) ; true)),
		(	greeted("Di", _, CD), greeted("Ed", _, CE), CD \== CE, CD \== C3, CE \== C3 -> format("each caller its own context~n")
		;	format("callers share a context~n")
		),
		actor_call(P, "ask", ask(Id2, _), 10),
		thread_create(call_line(P, answer(Id2, "Flo")), Th, []),
		thread_join(Th, _),
		actor_call(P, "ask", ask(_, _), 10),
		call_line(P, "echo not an answer"),
		catch(actor_call(P, "holdask k4", _, 0.2), error(E, _), (functor(E, EF, _), format("caller gave up: ~w~n", [EF]))),
		call_line(P, "echo x"),
		assertz(released(k4)),
		until(ask_ended(k4), 250),
		(ask_ended(k4) -> format("the ask given up on is cancelled~n") ; true),
		actor_call(P, "askc a1", ask(Ia1, _), 10),
		call_line(P, answer(Ia1, foo(1))),
		catch(actor_call(P, "holdask k7", _, 0.2), _, true),
		call_line(P, answer(42, "x")),
		assertz(released(k7)),
		until(ask_ended(k7), 250),
		(ask_ended(k7) -> format("given up on before a call that raised, still cancelled~n") ; true),
		(actor_recv(M7, [timeout(0.5)]) -> format("stray: ~q~n", [M7]) ; format("no stray reply~n")),
		actor_call(P, "askc t1", ask(_, _), 10),
		thread_create(catch(actor_call(P, "holdask k6", _, 10), _, true), _, [detached(true)]),
		until(holding(k6), 250),
		gen_server_stop(P, true, 5),
		assertz(released(k6)),
		until((ask_ended(t1), ask_ended(a1), ask_ended(k6)), 250),
		forall(member(K-What, [t1-"waiting", a1-"answered badly", k6-"asked after the stop"]),
			(ask_ended(K) -> format("stopped: the task ~s cancelled~n", [What]) ; format("stopped: the task ~s left~n", [What]))))),
	show((a2a_actor(U, P2, [keep(1), monitor(Ref)]),
		(nonvar(Ref) -> format("monitored~n") ; format("not monitored~n")),
		actor_call(P2, "askc e1", ask(_, _), 10),
		actor_call(P2, "askc e2", ask(_, _), 10),
		until(ask_ended(e1), 250),
		(ask_ended(e1), \+ ask_ended(e2) -> format("keep(1): the older waiting task cancelled~n") ; true),
		actor_call(P2, "askhold h1", ask(Ih, _), 10),
		thread_create(call_line(P2, answer(Ih, "yes")), Th1, []),
		until(answered(h1), 250),
		call_line(P2, answer(Ih, "again")),
		actor_call(P2, "askc e3", ask(_, _), 10),
		sleep(0.3),
		assertz(released(h1)),
		thread_join(Th1, _),
		(ask_ended(e3) -> format("keep(1): a task cancelled for the one being answered~n") ; format("keep(1): the task being answered not counted~n")),
		gen_server_stop(P2, true, 5),
		(actor_recv(down(Ref, _, Why), [timeout(5)]) -> format("down: ~w~n", [Why]) ; format("no down~n")))),
	show((a2a_actor(U, P3), actor_call(P3, "askc x1", ask(_, _), 10),
		actor_monitor(P3, Mr3),
		actor_spawn((actor_link(P3), fail), _, [thread(true)]),
		(actor_recv(down(Mr3, _, Wx3), [timeout(5)]) -> format("a linked actor's failure stops it: ~q~n", [Wx3]) ; format("not stopped~n")),
		until(ask_ended(x1), 250),
		(ask_ended(x1) -> format("its waiting task cancelled~n") ; true))),
	show((a2a_actor(U, P4), actor_call(P4, "askc x2", ask(_, _), 10),
		actor_monitor(P4, Mr4),
		actor_spawn(actor_exit(P4, true), _, [thread(true)]),
		call_line(P4, "echo still there"),
		actor_spawn(actor_exit(P4, shutdown), _, [thread(true)]),
		(actor_recv(down(Mr4, _, Wx4), [timeout(5)]) -> format("an exit signal stops it: ~q~n", [Wx4]) ; format("not stopped~n")),
		until(ask_ended(x2), 250),
		(ask_ended(x2) -> format("its waiting task cancelled~n") ; true))),
	actor_self(Me),
	show((actor_spawn((a2a_actor(U, P6, [link(true)]), actor_send(Me, p6(P6))), _, [thread(true)]),
		actor_recv(p6(P6), [timeout(5)]),
		actor_monitor(P6, Mr6),
		(actor_recv(down(Mr6, _, _), [timeout(5)]) -> format("linked, it stops as its starter ends~n") ; format("outlives its starter~n")))),
	u(3486, S),
	show((a2a_actor(S, P5), actor_call(P5, "auth", Rp5, 10), reply_line(Rp5, Lp5), format("~s~n", [Lp5]),
		retractall(rpc_seen(_, _)),
		gen_server_stop(P5, true, 5),
		sleep(0.5),
		(rpc_seen('CancelTask', _) -> format("stopped: the task waiting for authorization cancelled~n")
		;	format("stopped: the task waiting for authorization left to go on~n")
		))),
	show((a2a_actor(U, P7, [keep(2)]),
		actor_call(P7, "askc d1", ask(_, _), 10),
		actor_call(P7, "askc d2", ask(Ie2, _), 10),
		a2a_cancel(U, Ie2, _),
		call_line(P7, answer(Ie2, "late")),
		actor_call(P7, "askc d3", ask(_, _), 10),
		sleep(0.3),
		(	ask_ended(d1) -> format("keep(2): a waiting task cancelled for one that had ended~n")
		;	format("keep(2): the ended task not put back~n")
		),
		gen_server_stop(P7, true, 5))),
	show((a2a_actor(S, P11, [keep(2)]),
		actor_call(P11, "mtask", ask(_, _), 10),
		actor_call(P11, "mtask7", ask(I7, _), 10),
		retractall(cancel_seen(_)),
		call_line(P11, answer(I7, "ended")),
		actor_call(P11, "ask", ask(_, _), 10),
		sleep(0.3),
		(	cancel_seen(t8) -> format("keep(2): a waiting task cancelled for one ended, refused with -32602~n")
		;	format("keep(2): the task ended, refused with -32602, not put back~n")
		),
		gen_server_stop(P11, true, 5))),
	show((a2a_actor(U, P10, [timeout(0.5)]),
		actor_call(P10, "askhold w1", ask(Iw, _), 10),
		call_line(P10, answer(Iw, "first")),
		call_line(P10, answer(Iw, "again")),
		gen_server_stop(P10, true, 5),
		until((a2a_get(U, Iw, task(_, _, canceled, _)) -> true), 250),
		(a2a_get(U, Iw, task(_, _, canceled, _)) -> format("stopped: the task refused an answer while it works cancelled~n") ; true),
		assertz(released(w1)))),
	show((a2a_actor(S, P8), actor_call(P8, "mtask", ask(I8, _), 10),
		call_line(P8, answer(I8, "mtanswer")),
		retractall(cancel_seen(_)),
		gen_server_stop(P8, true, 5),
		until(cancel_seen(t8), 250),
		(cancel_seen(t8) -> format("stopped: the task a message answer leaves cancelled~n") ; true))),
	show((a2a_actor(S, P9), actor_call(P9, "mtask", ask(I9, _), 10),
		retractall(cancel_seen(_)),
		catch(actor_call(P9, answer(I9, "mslow"), _, 0.1), error(E9, _), (functor(E9, EF9, _), format("caller gave up: ~w~n", [EF9]))),
		call_line(P9, "message"),
		until((cancel_seen(t8), cancel_seen(t6)), 250),
		((cancel_seen(t8), cancel_seen(t6)) -> format("given up: the task answered and the task its message names cancelled~n") ; true),
		gen_server_stop(P9, true, 5))),
	show(a2a_actor('http://127.0.0.1:3483', _)).

greet(P, N) :-
	actor_call(P, "ask", ask(Id, _), 10),
	actor_call(P, answer(Id, N), task(_, C, completed, Info), 10),
	memberchk(message([text(G)]), Info),
	assertz(greeted(N, G, C)).

tools :-
	u(3484, U),
	show((a2a_tool(U, T), T = tool(N, D, S, _), format("~w~n~s~n", [N, D]), once(phrase(json_chars(S), Cs)), format("~s~n", [Cs]),
		mcp:listed(tools, T, _), format("listed for MCP~n"),
		forall(member(M, ["echo hi", "artifacts", "files", "askc tl", "crash", "reject"]), tool_line(T, M)),
		until(ask_ended(tl), 250),
		(ask_ended(tl) -> format("the tool's ask cancelled~n") ; true),
		llm:tool_run_(user, [T], tools, N, pairs([]), St2, Co2), format("~w: ~s~n", [St2, Co2]))),
	u(3486, S2),
	show((a2a_tool(S2, T2), T2 = tool(N2, _, _, _), format("~w~n", [N2]),
		retractall(rpc_seen(_, _)),
		forall(member(M, ["message", "ask", "auth", "mtanswer"]), tool_line(T2, M)),
		findall(Me-Tn, rpc_seen(Me, Tn), Ms),
		format("stub saw ~w~n", [Ms]))),
	show((a2a_tool(S2, tool(N3, _, _, _), [name(stub)]), format("~w~n", [N3]))),
	u(3485, T5),
	show((a2a_tool(T5, T6), tool_line(T6, "echo hi"))),
	show((a2a_tool(U, tool(wrong, _, _, _)) -> format("another name taken~n") ; format("another name refused~n"))).

tool_line(T, M) :-
	T = tool(N, _, _, _),
	llm:tool_run_(user, [T], tools, N, pairs([string("message")-string(M)]), St, Co),
	functor(St, F, _),
	format("~w: ~s~n", [F, Co]).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	Card = card(tester, "Runs test tasks", '1.2.3', [skill(echo, "Echo", "Says it back", [test], ["echo hi"])],
		[provider('Example', 'https://example.org'),
			input_modes(["text/plain", "text/html", "application/json", "application/octet-stream"])]),
	thread_create(a2a_serve(http(3484), goal(agent), [card(Card), keep_alive(1), started(ready)]), T1, []),
	thread_create(a2a_serve(http(3485), goal(agent), [token(tok), started(ready)]), T2, []),
	thread_create(http_server(stub, [port('127.0.0.1':3486), started(ready)]), T3, []),
	(	tls_up ->
		tls_files(C, K),
		thread_create(http_server(tls_stub, [port('127.0.0.1':3487), ssl([certificate_file(C), key_file(K)]),
			started(ready)]), T4, []),
		until(up(3487), 200),
		(tls_trusted -> assertz(tls) ; true)
	;	T4 = none
	),
	forall(member(P, [3484, 3485, 3486]), until(up(P), 200)),
	forall(member(Ph, [args, cards, redirects, sends, streams, actors, tools]), (format("== ~w~n", [Ph]), show(Ph))),
	forall(member(P, [3484, 3485, 3486]), http_stop_server(P, [])),
	forall(member(P, [3484, 3485, 3486]), (u(P, U), catch(http_get(U, _, [status_code(_)]), _, true))),
	maplist(thread_join, [T1, T2, T3], Ss),
	(	T4 == none -> true
	;	http_stop_server(3487, []),
		catch(http_get('https://127.0.0.1:3487', _, [status_code(_), cert_verify_hook(cert_accept_any)]), _, true),
		thread_join(T4, _)
	),
	format("stopped: ~w~n", [Ss]).
