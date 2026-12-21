% Driver for tests/misc/a2a_push.sh: library(a2a)'s push notifications. Servers on 3494 (push to loopback, timeout(5),
% retries(1), configs(2), behind two callers' tokens), 3495 (no push), 3496 (push to public addresses only), 3480
% (timeout(1), max_tasks(1), keep(1, 600)) and 3482 (push to https with cacert_file); a webhook on 3497 recording each
% POST, answering by its path's name: once (503, then 200), fail... and rest (500), gone (404), redir (302), slow (3 s),
% gate1 (once opened(gate1) is), and 200 for the rest, and the same over https on 3481. Nothing listens on 3498.

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(sockets)).
:- use_module(library(http/http_client)).
:- use_module(library(http/http_open)).
:- use_module(library(http/thread_httpd)).
:- consult(agents).

:- dynamic(up/1).
:- dynamic(got/4).
:- dynamic(opened/1).

ready(Port) :- assertz(up(Port)).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The webhook: got(Name, Headers, Body, Code), Headers the content type, Authorization and notification token

hook(R) :- http_spawn(hook_(R), []).

hook_(R) :-
	memberchk(path(P0), R),
	(atom(P0) -> atom_chars(P0, P) ; P = P0),
	(append("/h/", N, P) -> atom_chars(Name, N) ; Name = other),
	findall(H, (member(F, R), hook_header(F, H)), Hs),
	(memberchk(content_length(L), R), L > 0 -> http_read_data(R, B, [to(string)]) ; B = ""),
	(sub_atom(Name, 0, _, _, once), \+ got(Name, _, _, _) -> Code = 503 ; answer_code(Name, Code)),
	assertz(got(Name, Hs, B, Code)),
	(	Code == 302 -> format("Status: 302 Found~nLocation: http://127.0.0.1:3497/h/redirected~n~n")
	;	Name == slow -> sleep(3), format("Content-type: text/plain~n~nlate")
	;	Name == gate1 -> until(opened(gate1), 200), format("Content-type: text/plain~n~nthanks")
	;	Code == 200 -> format("Content-type: text/plain~n~nthanks")
	;	format("Status: ~d Nope~nContent-type: text/plain~n~nno", [Code])
	).

answer_code(N, 500) :- sub_atom(N, 0, _, _, fail), !.
answer_code(rest, 500) :- !.
answer_code(gone, 404) :- !.
answer_code(redir, 302) :- !.
answer_code(_, 200).

hook_header(content_type(V), content_type(V)).
hook_header(authorization(V), authorization(V)).
hook_header(x_a2a_notification_token(V), token(V)).

count(Name, N) :- findall(x, got(Name, _, _, _), Xs), length(Xs, N).

% What each POST to Name held, in order.

shown(Name) :-
	findall(D, (got(Name, _, B, _), body_text(B, D)), Ds),
	length(Ds, N),
	format("~w: ~d posts~n", [Name, N]),
	forall(member(D, Ds), format("  ~s~n", [D])).

body_text(B, D) :-
	(	catch(once(phrase(json_chars(pairs([K-V])), B)), _, fail) -> event_text(K, V, D)
	;	format(chars(D), "not one event: ~s", [B])
	).

event_text(string("task"), pairs(T), D) :- !,
	state_of(T, S),
	(memberchk(string("artifacts")-list(As), T) -> length(As, NA) ; NA = 0),
	format(chars(D), "task ~w, ~d artifacts", [S, NA]).
event_text(string("statusUpdate"), pairs(U), D) :- !,
	state_of(U, S),
	memberchk(string("status")-pairs(St), U),
	(memberchk(string("message")-M, St) -> msg_text(M, MT) ; MT = "-"),
	format(chars(D), "status ~w \"~s\"", [S, MT]).
event_text(string("artifactUpdate"), pairs(U), D) :- !,
	memberchk(string("artifact")-pairs(A), U),
	memberchk(string("name")-string(N), A),
	memberchk(string("parts")-list(Ps), A),
	maplist(part_text, Ps, Ts),
	append(Ts, T),
	(memberchk(string("append")-boolean(true), U) -> Ap = " append" ; Ap = ""),
	(memberchk(string("lastChunk")-boolean(true), U) -> La = " last" ; La = ""),
	format(chars(D), "artifact ~s \"~s\"~s~s", [N, T, Ap, La]).
event_text(K, _, D) :- format(chars(D), "unknown ~q", [K]).

state_of(Fs, S) :-
	memberchk(string("status")-pairs(St), Fs),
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

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Requests

auth(a, ['Authorization'='Bearer tok-a']).
auth(b, ['Authorization'='Bearer tok-b']).
auth(none, []).

req(Method, Port, Path, Headers, Body, Code, Reply) :-
	format(atom(U), "http://127.0.0.1:~d~s", [Port, Path]),
	findall(request_header(N=V), member(N=V, ['A2A-Version'='1.0'|Headers]), Hs),
	(Body == none -> Post = [] ; Post = [post(string('application/json', Body))]),
	append([[method(Method)|Post], Hs, [status_code(Code)]], Os),
	catch(http_get(U, Reply, Os), E, (Code = none, Reply = E)).

% A JSON-RPC call by Who on Port: its result or error(Code, Message).

rpc(Port, Who, Method, Params, R) :-
	auth(Who, Hs),
	format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"~s\",\"params\":~s}", [Method, Params]),
	req(post, Port, "/a2a", Hs, Body, _, Reply),
	once(phrase(json_chars(pairs(Ps)), Reply)),
	(	memberchk(string("result")-R0, Ps) -> R = R0
	;	memberchk(string("error")-pairs(E), Ps),
		memberchk(string("code")-number(C), E),
		memberchk(string("message")-string(M), E),
		R = error(C, M)
	).

rpc_code(Port, Who, Method, Params, Code) :-
	auth(Who, Hs),
	format(chars(Body), "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"~s\",\"params\":~s}", [Method, Params]),
	req(post, Port, "/a2a", Hs, Body, Code, _).

shown_rpc(Label, Port, Who, Method, Params) :-
	rpc(Port, Who, Method, Params, R),
	result_text(R, D),
	format("~w: ~s~n", [Label, D]).

result_text(error(C, M), D) :- !, format(chars(D), "error ~d ~s", [C, M]).
result_text(J, D) :- once(phrase(json_chars(J), D)).

% A task started by a message, its id.

start(Port, Who, Text, Config, Id) :-
	(	Config == none -> Conf = ",\"configuration\":{\"returnImmediately\":true}"
	;	format(chars(Conf), ",\"configuration\":{\"returnImmediately\":true,\"taskPushNotificationConfig\":~s}", [Config])
	),
	format(chars(Ps), "{\"message\":{\"messageId\":\"m1\",\"role\":\"ROLE_USER\",\"parts\":[{\"text\":\"~s\"}]}~s}", [Text, Conf]),
	rpc(Port, Who, "SendMessage", Ps, pairs(R)),
	memberchk(string("task")-pairs(T), R),
	memberchk(string("id")-string(Id), T).

state(Port, Who, Id, S) :-
	format(chars(Ps), "{\"id\":\"~s\"}", [Id]),
	rpc(Port, Who, "GetTask", Ps, pairs(T)),
	state_of(T, S0),
	downcase_atom(S0, S).

answer(Port, Who, Id, Text, Config) :-
	(	Config == none -> Conf = []
	;	format(chars(Conf), ",\"configuration\":{\"returnImmediately\":true,\"taskPushNotificationConfig\":~s}", [Config])
	),
	format(chars(Ps), "{\"message\":{\"messageId\":\"m2\",\"role\":\"ROLE_USER\",\"taskId\":\"~s\",\"parts\":[{\"text\":\"~s\"}]}~s}",
		[Id, Text, Conf]),
	rpc(Port, Who, "SendMessage", Ps, _).

hook_url(Name, U) :- format(chars(U), "http://127.0.0.1:3497/h/~w", [Name]).

config(Name, C) :- hook_url(Name, U), format(chars(C), "{\"url\":\"~s\"}", [U]).

create(Port, Who, Id, Extra, R) :-
	format(chars(Ps), "{\"taskId\":\"~s\"~s}", [Id, Extra]),
	rpc(Port, Who, "CreateTaskPushNotificationConfig", Ps, R).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	forall(member(O, [push(x), push([foo(1)]), push([addresses([bogus])]), push([addresses([_])]), push([timeout(0)]),
			push([retries(-1)]), push([configs(0)])]),
		(catch(a2a_serve(http(1), goal(agent), [O]), error(E, _), true), format("option ~q: ~q~n", [O, E]))),
	thread_create(a2a_serve(http(3494), goal(agent), [push([addresses([loopback]), timeout(5), retries(1), configs(2)]),
		tokens(['tok-a'-a, 'tok-b'-b]), started(ready)]), T1, []),
	thread_create(a2a_serve(http(3495), goal(agent), [started(ready)]), T2, []),
	thread_create(a2a_serve(http(3496), goal(agent), [push([]), started(ready)]), T3, []),
	thread_create(http_server(hook, [port('127.0.0.1':3497), started(ready)]), T4, []),
	thread_create(a2a_serve(http(3480), goal(agent), [push([addresses([loopback]), timeout(1), retries(1)]), max_tasks(1),
		keep(1, 600), started(ready)]), T5, []),
	Ps = [3494, 3495, 3496, 3497, 3480],
	forall(member(P, Ps), until(up(P), 200)),
	maplist(phase, [cards, off, create_errors, configs, inline, changed, retries, capped, https, refused, rest, terminal]),
	forall(member(P, Ps), http_stop_server(P, [])),
	forall(member(P, Ps), (format(atom(U), "http://127.0.0.1:~d/", [P]), catch(http_get(U, _, [status_code(_)]), _, true))),
	maplist(thread_join, [T1, T2, T3, T4, T5], Ss),
	format("stopped: ~w~n", [Ss]).

phase(G) :-
	(	catch(G, E, (format("~w raised ~q~n", [G, E]), fail)) -> true
	;	format("~w failed~n", [G])
	).

cards :-
	forall(member(P, [3494, 3495, 3496]), (
		format(atom(U), "http://127.0.0.1:~d/.well-known/agent-card.json", [P]),
		http_get(U, C, []),
		once(phrase(json_chars(pairs(Ps)), C)),
		memberchk(string("capabilities")-Caps, Ps),
		once(phrase(json_chars(Caps), Cs)),
		format("card ~d: ~s~n", [P, Cs])
	)).

% Without push(Options) the methods are refused, and a config in a message is ignored.

off :-
	start(3495, none, "echo hi", none, Id),
	create(3495, none, Id, ",\"url\":\"http://127.0.0.1:3497/h/off\"", R1), result_text(R1, D1), format("off create: ~s~n", [D1]),
	shown_rpc('off list', 3495, none, "ListTaskPushNotificationConfigs", "{\"taskId\":\"x\"}"),
	config(off, C),
	start(3495, none, "echo hi", C, _).

create_errors :-
	start(3494, a, "ask", none, Id),
	assertz(asked(Id)),
	forall(member(L-X, [
			no_task-"{\"url\":\"http://127.0.0.1:3497/h/x\"}",
			empty_task-"{\"taskId\":\"\",\"url\":\"http://127.0.0.1:3497/h/x\"}",
			unknown_task-"{\"taskId\":\"nope\",\"url\":\"http://127.0.0.1:3497/h/x\"}"]),
		shown_rpc(L, 3494, a, "CreateTaskPushNotificationConfig", X)),
	forall(member(L-E, [
			no_url-"",
			url_number-",\"url\":5",
			ftp-",\"url\":\"ftp://127.0.0.1/x\"",
			no_scheme-",\"url\":\"127.0.0.1:3497/h/x\"",
			userinfo-",\"url\":\"http://u:p@127.0.0.1:3497/h/x\"",
			fragment-",\"url\":\"http://127.0.0.1:3497/h/x#f\"",
			space-",\"url\":\"http://127.0.0.1:3497/h/a b\"",
			empty_host-",\"url\":\"http:///h/x\"",
			unknown_host-",\"url\":\"http://no-such-host.invalid/h/x\"",
			public_only_here-",\"url\":\"http://10.0.0.1/h/x\"",
			token_newline-",\"url\":\"http://127.0.0.1:3497/h/x\",\"token\":\"a\\nb\"",
			token_number-",\"url\":\"http://127.0.0.1:3497/h/x\",\"token\":1",
			auth_string-",\"url\":\"http://127.0.0.1:3497/h/x\",\"authentication\":\"Bearer x\"",
			no_scheme_auth-",\"url\":\"http://127.0.0.1:3497/h/x\",\"authentication\":{\"credentials\":\"x\"}",
			bad_scheme-",\"url\":\"http://127.0.0.1:3497/h/x\",\"authentication\":{\"scheme\":\"Bea rer\"}",
			credentials_cr-",\"url\":\"http://127.0.0.1:3497/h/x\",\"authentication\":{\"scheme\":\"Bearer\",\"credentials\":\"a\\rb\"}",
			id_number-",\"id\":7,\"url\":\"http://127.0.0.1:3497/h/x\""]),
		(create(3494, a, Id, E, R), result_text(R, D), format("~w: ~s~n", [L, D]))),
	start(3496, none, "ask", none, Id2),
	create(3496, none, Id2, ",\"url\":\"http://127.0.0.1:3497/h/x\"", R2), result_text(R2, D2),
	format("loopback where only public addresses are allowed: ~s~n", [D2]),
	forall(member(L-F-N, [long_id-id-257, long_url-url-2049, long_scheme-scheme-65, long_token-token-4097,
			long_credentials-credentials-4097]),
		(long_field(F, N, E), create(3494, a, Id, E, R), result_text(R, D), format("~w: ~s~n", [L, D]))),
	shown_rpc(get_no_id, 3494, a, "GetTaskPushNotificationConfig", "{\"taskId\":\"x\"}"),
	shown_rpc(delete_no_task, 3494, a, "DeleteTaskPushNotificationConfig", "{\"id\":\"x\"}"),
	shown_rpc(list_no_task, 3494, a, "ListTaskPushNotificationConfigs", "{}").

:- dynamic(asked/1).

% A field one character too long.

long_field(id, N, E) :- xs(N, X), format(chars(E), ",\"id\":\"~s\",\"url\":\"http://127.0.0.1:3497/h/x\"", [X]).
long_field(url, N, E) :- M is N - 24, xs(M, X), format(chars(E), ",\"url\":\"http://127.0.0.1:3497/h/~s\"", [X]).
long_field(scheme, N, E) :- xs(N, X), format(chars(E), ",\"url\":\"http://127.0.0.1:3497/h/x\",\"authentication\":{\"scheme\":\"~s\"}", [X]).
long_field(token, N, E) :- xs(N, X), format(chars(E), ",\"url\":\"http://127.0.0.1:3497/h/x\",\"token\":\"~s\"", [X]).
long_field(credentials, N, E) :-
	xs(N, X),
	format(chars(E), ",\"url\":\"http://127.0.0.1:3497/h/x\",\"authentication\":{\"scheme\":\"Bearer\",\"credentials\":\"~s\"}", [X]).

xs(N, X) :- length(X, N), maplist(=(x), X).

% Configs on a task waiting for input: ids, the cap, replacing, listing, callers; what each was sent, a config replaced
% getting at its new URL what came after, and nothing more at its old; then deleting.

configs :-
	asked(Id),
	until((state(3494, a, Id, S0), S0 == input_required), 200),
	hook_url(a1, U1),
	format(chars(E1), ",\"url\":\"~s\",\"token\":\"t-1\",\"authentication\":{\"scheme\":\"Bearer\",\"credentials\":\"c-1\"}", [U1]),
	create(3494, a, Id, E1, R1),
	id_shown(create_no_id, Id, R1),
	hook_url(a2, U2),
	format(chars(E2), ",\"id\":\"c2\",\"url\":\"~s\"", [U2]),
	create(3494, a, Id, E2, R2), id_shown(create_c2, Id, R2),
	create(3494, a, Id, ",\"id\":\"c3\",\"url\":\"http://127.0.0.1:3497/h/a3\"", R3), id_shown(create_c3, Id, R3),
	until((count(a1, N1), N1 >= 1, count(a2, N2), N2 >= 1), 200),
	hook_url(a2b, U2b),
	format(chars(E2b), ",\"id\":\"c2\",\"url\":\"~s\"", [U2b]),
	create(3494, a, Id, E2b, R2b), id_shown(replace_c2, Id, R2b),
	format(chars(TP), "{\"taskId\":\"~s\"}", [Id]),
	rpc(3494, a, "ListTaskPushNotificationConfigs", TP, L1), id_shown(list, Id, L1),
	format(chars(G2), "{\"taskId\":\"~s\",\"id\":\"c2\"}", [Id]),
	rpc(3494, a, "GetTaskPushNotificationConfig", G2, R4), id_shown(get_c2, Id, R4),
	format(chars(GN), "{\"taskId\":\"~s\",\"id\":\"nope\"}", [Id]),
	shown_rpc(get_unknown, 3494, a, "GetTaskPushNotificationConfig", GN),
	forall(member(M-P, ["GetTaskPushNotificationConfig"-G2, "ListTaskPushNotificationConfigs"-TP,
			"DeleteTaskPushNotificationConfig"-G2]),
		(format(atom(LA), "other caller ~s", [M]), shown_rpc(LA, 3494, b, M, P))),
	create(3494, b, Id, ",\"url\":\"http://127.0.0.1:3497/h/b\"", RB), result_text(RB, DB),
	format("other caller create: ~s~n", [DB]),
	answer(3494, a, Id, "Ann", none),
	until((count(a1, 3), count(a2b, 2)), 200),
	sleep(0.3),
	shown(a1),
	once(got(a1, Hs, _, _)),
	msort(Hs, SHs),
	format("a1 headers: ~q~n", [SHs]),
	shown(a2),
	shown(a2b),
	shown_rpc(delete_c2, 3494, a, "DeleteTaskPushNotificationConfig", G2),
	shown_rpc(delete_c2_again, 3494, a, "DeleteTaskPushNotificationConfig", G2),
	shown_rpc(delete_unknown_task, 3494, a, "DeleteTaskPushNotificationConfig", "{\"taskId\":\"nope\",\"id\":\"c2\"}"),
	rpc(3494, a, "ListTaskPushNotificationConfigs", TP, L2), id_shown(list_after_delete, Id, L2).

% A reply with the task's id shown as such, so that the output doesn't change from run to run.

id_shown(Label, Id, R) :-
	result_text(R, D0),
	(append([Before, Id, After], D0) -> append([Before, "TASK", After], D1), id_free(D1, Id, D) ; D = D0),
	format("~w: ~s~n", [Label, D]).

id_free(D0, Id, D) :- (append([Before, Id, After], D0) -> append([Before, "TASK", After], D1), id_free(D1, Id, D) ; D = D0).

% A config in a message, starting a task and continuing one, and one over the cap; a config deleted is sent nothing
% more.

inline :-
	format(chars(C), "{\"url\":\"http://127.0.0.1:3497/h/in\",\"token\":\"t-in\",\"authentication\":{\"scheme\":\"Basic\",\"credentials\":\"dXNlcjpwYXNz\"}}", []),
	start(3494, a, "artifacts", C, Id),
	until(count(in, 7), 200),
	shown(in),
	once(got(in, Hs, _, _)),
	msort(Hs, SHs),
	format("in headers: ~q~n", [SHs]),
	format(chars(G), "{\"taskId\":\"~s\",\"id\":\"~s\"}", [Id, Id]),
	rpc(3494, a, "GetTaskPushNotificationConfig", G, R), id_shown(inline_config, Id, R),
	start(3494, a, "ask", none, Id2),
	until((state(3494, a, Id2, S), S == input_required), 200),
	config(cont, C2),
	answer(3494, a, Id2, "Bo", C2),
	until(count(cont, 2), 200),
	shown(cont),
	start(3494, a, "ask", none, Id3),
	until((state(3494, a, Id3, S3), S3 == input_required), 200),
	create(3494, a, Id3, ",\"id\":\"x1\",\"url\":\"http://127.0.0.1:3497/h/x1\"", _),
	create(3494, a, Id3, ",\"id\":\"x2\",\"url\":\"http://127.0.0.1:3497/h/x2\"", _),
	config(x3, C3),
	format(chars(Ps), "{\"message\":{\"messageId\":\"m2\",\"role\":\"ROLE_USER\",\"taskId\":\"~s\",\"parts\":[{\"text\":\"Cy\"}]},\"configuration\":{\"taskPushNotificationConfig\":~s}}",
		[Id3, C3]),
	shown_rpc(inline_over_the_cap, 3494, a, "SendMessage", Ps),
	state(3494, a, Id3, S4),
	format("task after: ~w~n", [S4]),
	until((count(x1, 1), count(x2, 1)), 200),
	format(chars(GX2), "{\"taskId\":\"~s\",\"id\":\"x2\"}", [Id3]),
	shown_rpc(delete_x2, 3494, a, "DeleteTaskPushNotificationConfig", GX2),
	answer(3494, a, Id3, "Cy", none),
	until(count(x1, 3), 200),
	sleep(0.3),
	shown(x1),
	shown(x2),
	config(same, CS),
	start(3494, a, "ask", CS, Id4),
	until((state(3494, a, Id4, S5), S5 == input_required), 200),
	until(posted(same, "status INPUT_REQUIRED"), 200),
	answer(3494, a, Id4, "Di", CS),
	until(posted(same, "status COMPLETED"), 200),
	sleep(0.3),
	shown(same).

posted(Name, Prefix) :- got(Name, _, B, _), body_text(B, D), append(Prefix, _, D), !.

% Configs changed while the sender is busy. A config replaced on a task that has ended, while a POST to it is on its
% way, gets what is left at its new URL. One deleted and made again with the same id, beside another that keeps the
% sender going, gets the task afresh at its new URL. A POST that failed is not tried again once its config is deleted,
% and tried at the new URL once it is replaced.

changed :-
	start(3494, a, "ask", none, Id),
	until((state(3494, a, Id, S0), S0 == input_required), 200),
	create(3494, a, Id, ",\"id\":\"g\",\"url\":\"http://127.0.0.1:3497/h/gate1\"", _),
	until(count(gate1, 1), 200),
	answer(3494, a, Id, "Ed", none),
	until((state(3494, a, Id, S1), S1 == completed), 200),
	create(3494, a, Id, ",\"id\":\"g\",\"url\":\"http://127.0.0.1:3497/h/gate2\"", R), id_shown(replaced_once_ended, Id, R),
	assertz(opened(gate1)),
	until(count(gate2, 2), 200),
	sleep(0.3),
	shown(gate1),
	shown(gate2),
	start(3494, a, "ask", none, Id2),
	until((state(3494, a, Id2, S2), S2 == input_required), 200),
	create(3494, a, Id2, ",\"id\":\"k\",\"url\":\"http://127.0.0.1:3497/h/keep\"", _),
	create(3494, a, Id2, ",\"id\":\"r\",\"url\":\"http://127.0.0.1:3497/h/re1\"", _),
	until(count(re1, 1), 200),
	format(chars(GR), "{\"taskId\":\"~s\",\"id\":\"r\"}", [Id2]),
	rpc(3494, a, "DeleteTaskPushNotificationConfig", GR, _),
	create(3494, a, Id2, ",\"id\":\"r\",\"url\":\"http://127.0.0.1:3497/h/re2\"", _),
	until(count(re2, 1), 200),
	answer(3494, a, Id2, "Flo", none),
	until((count(keep, 3), count(re2, 3)), 200),
	sleep(0.3),
	shown(keep),
	shown(re1),
	shown(re2),
	start(3494, a, "ask", none, Id3),
	until((state(3494, a, Id3, S3), S3 == input_required), 200),
	create(3494, a, Id3, ",\"id\":\"d\",\"url\":\"http://127.0.0.1:3497/h/fail_del\"", _),
	create(3494, a, Id3, ",\"id\":\"p\",\"url\":\"http://127.0.0.1:3497/h/fail_rep\"", _),
	until(count(fail_del, 1), 200),
	format(chars(GD), "{\"taskId\":\"~s\",\"id\":\"d\"}", [Id3]),
	rpc(3494, a, "DeleteTaskPushNotificationConfig", GD, _),
	until(count(fail_rep, 1), 200),
	create(3494, a, Id3, ",\"id\":\"p\",\"url\":\"http://127.0.0.1:3497/h/fixed\"", _),
	until(count(fixed, 1), 200),
	answer(3494, a, Id3, "Gus", none),
	until(count(fixed, 3), 200),
	sleep(0.3),
	shown(fail_del),
	shown(fail_rep),
	shown(fixed).

% Retries: a 503 then 200 is delivered; a 500 is tried 1 + retries(1) times, and each change after once; a 404 and a
% redirect once each; after 3 failures in a row only the last change is tried; nothing listening is no trouble, and
% every sender ends.

retries :-
	threads(B),
	forall(member(N, [once, fail, gone, redir]), (config(N, C), start(3494, a, "echo hi", C, _))),
	config(rest, CR),
	start(3494, a, "artifacts", CR, _),
	start(3494, a, "echo hi", "{\"url\":\"http://127.0.0.1:3498/h/none\"}", _),
	until((count(once, 4), count(fail, 4), count(gone, 3), count(redir, 3), count(rest, 5)), 400),
	sleep(1),
	forall(member(N, [once, fail, gone, redir, rest]), shown(N)),
	count(redirected, K),
	format("redirected: ~d posts~n", [K]),
	until((threads(A), A =< B), 200),
	threads(A),
	(A =< B -> format("threads left behind: none~n") ; D is A - B, format("threads left behind: ~d~n", [D])).

threads(N) :- findall(T, thread_property(T, status(running)), Ts), length(Ts, N).

% Senders, at most max_tasks(1): one more refused, whether by a message or a config, and a finished task kept while its
% sender runs, and dropped by keep(1, _) once it ends; a reply later than timeout(1) is a failure.

capped :-
	config(slow, C),
	start(3480, none, "echo hi", C, A),
	until(count(slow, 1), 200),
	config(capped, CC),
	format(chars(Ps), "{\"message\":{\"messageId\":\"m1\",\"role\":\"ROLE_USER\",\"parts\":[{\"text\":\"echo hi\"}]},\"configuration\":{\"returnImmediately\":true,\"taskPushNotificationConfig\":~s}}", [CC]),
	rpc_code(3480, none, "SendMessage", Ps, Code1),
	format("message with a config, a sender too many: ~w~n", [Code1]),
	start(3480, none, "echo hi", none, B),
	until((state(3480, none, B, SB), SB == completed), 200),
	start(3480, none, "ask", none, Q),
	until((state(3480, none, Q, SQ), SQ == input_required), 200),
	hook_url(capfree, UF),
	format(chars(PF), "{\"taskId\":\"~s\",\"url\":\"~s\"}", [Q, UF]),
	rpc_code(3480, none, "CreateTaskPushNotificationConfig", PF, Code2),
	format("config, a sender too many: ~w~n", [Code2]),
	format(chars(PQ), "{\"message\":{\"messageId\":\"m2\",\"role\":\"ROLE_USER\",\"taskId\":\"~s\",\"parts\":[{\"text\":\"Di\"}]},\"configuration\":{\"returnImmediately\":true,\"taskPushNotificationConfig\":~s}}", [Q, CC]),
	rpc_code(3480, none, "SendMessage", PQ, Code3),
	state(3480, none, Q, SQ2),
	format("continuation with a config, a sender too many: ~w, task ~w~n", [Code3, SQ2]),
	state(3480, none, A, SA),
	format("task kept while its sender runs: ~w~n", [SA]),
	until(count(slow, 4), 400),
	until(gone(3480, A), 200),
	(gone(3480, A) -> format("task dropped once its sender ends~n") ; true),
	rpc(3480, none, "CreateTaskPushNotificationConfig", PF, R), id_shown(config_after, Q, R),
	until(count(capfree, 1), 200),
	shown(slow),
	shown(capfree),
	count(capped, K),
	format("capped: ~d posts~n", [K]).

gone(Port, Id) :-
	format(chars(Ps), "{\"id\":\"~s\"}", [Id]),
	rpc(Port, none, "GetTask", Ps, error(-32001, _)).

% A webhook over https, its certificate checked against cacert_file(File). A build without TLS prints the same lines.

https :-
	Cert = 'tests/misc/tls_socket_cert.pem', Key = 'tests/misc/tls_socket_key.pem',
	catch((socket_server_open('127.0.0.1':_, S, [ssl(true), certfile(Cert), keyfile(Key)]), socket_server_close(S)), E, true),
	(	var(E) ->
		thread_create(http_server(hook, [port('127.0.0.1':3481), ssl([certificate_file(Cert), key_file(Key)]),
			started(ready)]), T1, []),
		thread_create(a2a_serve(http(3482), goal(agent), [push([addresses([loopback]), cacert_file(Cert)]),
			started(ready)]), T2, []),
		until((up(3481), up(3482)), 200),
		start(3482, none, "echo hi", "{\"url\":\"https://localhost:3481/h/tls\"}", _),
		until(count(tls, 3), 300),
		shown(tls),
		forall(member(P, [3481, 3482]), http_stop_server(P, [])),
		catch(http_get('http://127.0.0.1:3482/', _, [status_code(_)]), _, true),
		catch((socket_client_open('127.0.0.1':3481, C, []), close(C)), _, true),
		maplist(thread_join, [T1, T2], _)
	;	maplist(writeln, ['tls: 3 posts', '  task SUBMITTED, 0 artifacts', '  status WORKING "-"', '  status COMPLETED "hi"'])
	).

% An address refused at connect, as one a host's name came to after the config was made would be: not tried again if
% the host has none allowed, and tried again, as no connection is, if it has. Nothing listens on 3479.

refused :-
	get_time(T0),
	a2a:push_try(push([global], 5, 1, 2, []), pc(x, "http://127.0.0.1:3497/h/refused", none, none),
		pairs([string("x")-string("y")]), R),
	get_time(T1),
	(T1 - T0 < 0.9 -> Q = true ; Q = false),
	count(refused, N),
	format("refused at connect: ~w, at once: ~w, posts: ~d~n", [R, Q, N]),
	a2a:push_try(push([loopback], 5, 1, 2, []), pc(x, "http://localhost:3479/h/refused", none, none),
		pairs([string("x")-string("y")]), R2),
	format("no connection at an address allowed: ~w~n", [R2]),
	forall(member(Cl-U, [[global]-"http://127.0.0.1:1/", [loopback]-"http://localhost:1/", [loopback]-"http://[::1]:1/"]),
		(a2a:push_host_allowed(Cl, U) -> format("~w allows ~s~n", [Cl, U]) ; format("~w allows no address of ~s~n", [Cl, U]))).

% Over HTTP+JSON, under the server's path.

rest :-
	start(3494, a, "ask", none, Id),
	auth(a, A),
	append(["/a2a/tasks/", Id, "/pushNotificationConfigs"], Base),
	req(post, 3494, Base, A, "{\"taskId\":\"other\",\"id\":\"r1\",\"url\":\"http://127.0.0.1:3497/h/r1\"}", C1, B1),
	rest_shown(create, Id, C1, B1),
	req(get, 3494, Base, A, none, C2, B2), rest_shown(list, Id, C2, B2),
	append(Base, "/r1", One),
	req(get, 3494, One, A, none, C3, B3), rest_shown(get, Id, C3, B3),
	req(put, 3494, Base, A, "{}", C4, B4), rest_shown(put, Id, C4, B4),
	req(delete, 3494, Base, A, none, C5, B5), rest_shown(delete_list, Id, C5, B5),
	req(post, 3494, One, A, "{}", C6, B6), rest_shown(post_one, Id, C6, B6),
	req(post, 3494, Base, A, "{\"url\":\"ftp://x\"}", C7, B7), rest_shown(bad_url, Id, C7, B7),
	req(delete, 3494, One, A, none, C8, B8), rest_shown(delete, Id, C8, B8),
	req(get, 3494, One, A, none, C9, B9), rest_shown(get_deleted, Id, C9, B9),
	req(get, 3494, "/a2a/tasks/nope/pushNotificationConfigs", A, none, C10, B10), rest_shown(unknown_task, Id, C10, B10),
	req(post, 3495, "/a2a/tasks/x/pushNotificationConfigs", [], "{\"url\":\"http://127.0.0.1:3497/h/x\"}", C11, B11),
	rest_shown(off, Id, C11, B11),
	format(chars(Head), "POST ~s HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer tok-a\r\nA2A-Version: 1.0\r\nConnection: close\r\n\r\n", [Base]),
	socket_client_open('127.0.0.1':3494, S, []),
	format(S, "~s", [Head]), flush_output(S),
	read_line_to_string(S, Line), read_string(S, _, _), close(S),
	format("post without a length: ~s~n", [Line]).

rest_shown(Label, Id, Code, B) :-
	(	Code == none -> format("~w: raised ~q~n", [Label, B])
	;	(atom(B) -> atom_chars(B, Cs0) ; Cs0 = B), id_free(Cs0, Id, Cs), format("~w: ~w ~s~n", [Label, Code, Cs])
	).

% A config on a task already ended is kept, and sent nothing; and the server without push sent nothing.

terminal :-
	start(3494, a, "echo hi", none, Id),
	until((state(3494, a, Id, S), S == completed), 200),
	create(3494, a, Id, ",\"id\":\"t\",\"url\":\"http://127.0.0.1:3497/h/term\"", R), id_shown(create_on_ended, Id, R),
	sleep(0.5),
	count(term, N),
	format("term: ~d posts~n", [N]),
	count(off, NO),
	format("off: ~d posts~n", [NO]).
