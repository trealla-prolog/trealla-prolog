:- module(a2a, [a2a_serve/3, a2a_status/1, a2a_artifact/2, a2a_artifact/3, a2a_ask/2, a2a_task/2, a2a_reply/1,
	a2a_reject/1]).

% Prolog agents for A2A (Agent2Agent) clients, over A2A 1.0's JSON-RPC binding; see docs/a2a-bridge.md
%
%	greet(_) :- a2a_ask("Your name?", [text(Name)|_]), format(string(S), "Hello, ~s", [Name]), a2a_reply(S).
%
%	main :- a2a_serve(http(9999), goal(greet), [card(card(greeter, "Greets you", '1.0.0', [], []))]).
%
% a2a_serve(http(Port), +Agent, +Options) serves Agent till http_stop_server/2: its Agent Card at
% /.well-known/agent-card.json, and SendMessage, SendStreamingMessage, GetTask, ListTasks, CancelTask and
% SubscribeToTask POSTed to path(Path), '/a2a' by default. Each task runs in an actor with a thread of its own, so it
% needs threads. Agent is one of:
%
%	goal(Goal)		call(Goal, Parts) runs each task, Parts the first message's. Goal succeeding completes the
%				task, with the message given to a2a_reply/1 if any; failing or raising fails it, the error as text.
%	tools(Model, Tools)	llm_agent/4 with Tools, as mcp_serve/3 takes them, and Model its options, where system(Text)
%				is a system prompt. Each message is a task of its own: its text and data parts are the user's
%				turn, the model's reply the task's message, and the turns before it in its context the history.
%
% Goal and Tools run in user unless qualified, or Agent given as Module:Agent. Inside a task, Goal may call:
%
%	a2a_status(+Parts)		stays working, with Parts as its status message
%	a2a_artifact(+Name, +Parts)	emits an artifact; a2a_artifact/3 also takes append(true), adding Parts to the
%					artifact last emitted as Name, last_chunk(true), telling streams it is the last
%					part, and description(Text), and no other option
%	a2a_ask(+Parts, -Reply)		moves to input_required and waits for the client's next message, giving its parts:
%					at most ask_timeout(Secs), after which the task fails
%	a2a_task(-Id, -ContextId)	the task's ids, as strings
%	a2a_reply(+Parts)		the message the task completes with
%	a2a_reject(+Parts)		ends the task rejected, with Parts as its message
%
% Parts are a list of text(String), data(JSON), url(URL, Opts) and raw(Bytes, Opts), Bytes a string of byte values,
% sent as base64, and Opts holding media_type(Type), filename(Name) and metadata(JSON); text/2 and data/2 take Opts
% as well. JSON is a json_chars//1 term, and text where parts are expected is [text(Text)].
%
% Options:
%
%	card(card(Name, Description, Version, Skills, Opts))	each skill skill(Id, Name, Description, Tags, Examples), and
%			Opts holding provider(Organization, URL), documentation_url(URL), icon_url(URL), input_modes(Types) and
%			output_modes(Types), ["text/plain"] unless given. Without it the card is tpl's, with a skill for each
%			tool, or one for the goal.
%	url(URL)		the endpoint the card names, else the request's scheme, host and port, and Path
%	token(Token)	every request but the card's must present Authorization: Bearer Token, and the server listens on
%			every address, not 127.0.0.1 only; tokens([Token-Caller, ...]) gives each caller a token of its own, and
%			tasks and contexts of its own
%	origins(Origins)	as for mcp_serve/3: a request whose Origin header is neither loopback nor listed gets 403
%	max_tasks(N)	at most N tasks running, 100 unless given; a message that would start one more gets 503
%	max_body(Bytes)	a larger request gets 413, and one with no Content-Length 411; 1 MB unless given
%	ask_timeout(Secs)	how long a2a_ask/2 waits, 3600 unless given, or infinite
%	keep(N, Secs)	finished tasks kept for GetTask and ListTasks, at most N of them for at most Secs, and contexts
%			likewise, the least recently used dropped first; keep(100, 3600) unless given
%	turns(N)		the turns of a context that tools(Model, Tools) keeps as history, 20 unless given, and at most
%			a million characters of them
%	keep_alive(Secs)	how long a stream may be quiet before it gets a comment, 15 unless given
%	ssl(SSL), timeout(Secs), max_spawned(N) and started(Goal) go to http_server/2, Goal run where the agent is.
%
% A request needs A2A-Version: 1.0, or gets VersionNotSupportedError. Each but the card's GET moves to a thread of its
% own with http_spawn/2, its body read there, so a slow client, a large message, a SendMessage that waits for its
% task, as it does unless configuration.returnImmediately, or a stream holds up no other; max_spawned(N) bounds them,
% one more getting 503. A body refused is read and dropped first, up to 1 MB.
%
% SendStreamingMessage and SubscribeToTask reply with Server-Sent Events: the task, then each change to its status and
% artifacts, till it ends or asks for input, with a comment, ": keep-alive", after keep_alive(Secs) of quiet. A stream
% more than 100 changes behind gets the task's whole artifacts and its status in place of those it missed. The push
% notification methods get PushNotificationNotSupportedError, and GetExtendedAgentCard
% ExtendedAgentCardNotConfiguredError.
%
% A gateway is a trust boundary: its clients get whatever its agent does.

:- use_module(library(lists)).
:- use_module(library(assoc)).
:- use_module(library(json)).
:- use_module(library(llm)).
:- use_module(library(mcp)).
:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_client)).

a2a_serve(Transport, MAgent, Options) :-
	Ctx = a2a_serve/3,
	must_be(list, Options),
	(	var(Transport) -> throw(error(instantiation_error, Ctx))
	;	Transport = http(Port) -> must_be(integer, Port)
	;	throw(error(domain_error(a2a_transport, Transport), Ctx))
	),
	strip_module(MAgent, M0, Agent0),
	(atom(M0) -> M = M0 ; M = user),
	agent(Agent0, M, Ctx, Agent),
	(memberchk(path(P0), Options) -> llm:text_(P0, Path, Ctx) ; Path = "/a2a"),
	(memberchk(url(U0), Options) -> llm:text_(U0, Url, Ctx) ; Url = none),
	auth(Options, Ctx, Want),
	(Want == none -> Bind = '127.0.0.1':Port ; Bind = Port),
	(	memberchk(origins(Os0), Options) -> must_be(list, Os0), maplist(mcp:lower_text(Ctx), Os0, Origins)
	;	Origins = []
	),
	int_option(max_tasks, Options, 1, 100, MaxTasks),
	int_option(max_body, Options, 0, 1048576, MaxBody),
	int_option(turns, Options, 0, 20, Turns),
	(	memberchk(ask_timeout(AskT), Options) ->
		(	AskT == infinite -> true
		;	number(AskT), AskT > 0 -> true
		;	var(AskT) -> throw(error(instantiation_error, Ctx))
		;	throw(error(domain_error(ask_timeout, AskT), Ctx))
		)
	;	AskT = 3600
	),
	(	memberchk(keep_alive(KA), Options) ->
		(	number(KA), KA > 0 -> true
		;	var(KA) -> throw(error(instantiation_error, Ctx))
		;	throw(error(domain_error(keep_alive, KA), Ctx))
		)
	;	KA = 15
	),
	(	memberchk(keep(KeepN, KeepS), Options) ->
		must_be(integer, KeepN), must_be(number, KeepS),
		(KeepN >= 1, KeepS >= 0 -> true ; throw(error(domain_error(keep, keep(KeepN, KeepS)), Ctx)))
	;	KeepN = 100, KeepS = 3600
	),
	(memberchk(card(C0), Options) -> true ; default_card(Agent, C0)),
	card_json(C0, Want, Ctx, CardUrl, CardJ),
	(current_prolog_flag(threads, true) -> true ; throw(error(resource_error(threads), Ctx))),
	findall(O, (member(O0, Options), passed(M, O0, O)), Passed),
	gen_server_start(a2a:bridge, bc(Agent, MaxTasks, AskT, KeepN, KeepS, Turns, KA), B, [thread(true)]),
	(Agent = tools(_, _, _, _) -> Form = tools ; Form = goal),
	Srv = srv(B, Path, Want, Origins, MaxBody, card(CardUrl, CardJ), Url, Form, KA),
	setup_call_cleanup(true,
		http_server(a2a:http_request(Srv), [port(Bind)|Passed]),
		catch(gen_server_stop(B, true, 10), _, true)).

agent(A, _, Ctx, _) :- var(A), !, throw(error(instantiation_error, Ctx)).
agent(goal(G), M, _, goal(M:G)) :- !, must_be(callable, G).
agent(tools(Model, Tools0), M, Ctx, tools(TM, Opts, System, Tools)) :-
	!,
	must_be(list, Model),
	strip_module(M:Tools0, TM, Tools),
	must_be(list, Tools),
	maplist(mcp:listed(Ctx), Tools, _),
	(	select(system(S), Model, Opts) -> llm:text_(S, System, Ctx)
	;	Opts = Model, System = none
	).
agent(A, _, Ctx, _) :- throw(error(domain_error(a2a_agent, A), Ctx)).

% none, or the Authorization headers taken, each "Bearer Token"-Caller.

auth(Os, Ctx, Want) :-
	(	memberchk(tokens(Ts), Os) -> must_be(list, Ts), maplist(token_pair(Ctx), Ts, Want)
	;	memberchk(token(T), Os) -> token_pair(Ctx, T-default, P), Want = [P]
	;	Want = none
	).

token_pair(Ctx, P, Header-Caller) :-
	(	nonvar(P), P = T-Caller -> must_be(ground, Caller)
	;	throw(error(type_error(pair, P), Ctx))
	),
	llm:text_(T, Ts, Ctx),
	append("Bearer ", Ts, Header).

int_option(Name, Os, Min, Default, V) :-
	functor(O, Name, 1),
	(	memberchk(O, Os) -> arg(1, O, V),
		must_be(integer, V),
		(V >= Min -> true ; throw(error(domain_error(Name, V), a2a_serve/3)))
	;	V = Default
	).

passed(_, ssl(X), ssl(X)).
passed(_, timeout(X), timeout(X)).
passed(_, max_spawned(X), max_spawned(X)).
passed(M, started(G), started(Q)) :- (nonvar(G), G = _:_ -> Q = G ; Q = M:G).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The card, as a json_chars//1 term with Url unbound till a request names the server

default_card(goal(_), card(tpl, "A Trealla Prolog agent", V, [skill(agent, "Agent", "Takes a task", [], [])], [])) :-
	tpl_version(V).
default_card(tools(_, _, _, Tools), card(tpl, "A Trealla Prolog agent", V, Skills, [])) :-
	tpl_version(V),
	findall(skill(N, N, D, [], []), member(tool(N, D, _, _), Tools), Skills).

tpl_version(V) :-
	(	current_prolog_flag(version_data, trealla(A, B, C, _)) -> format(chars(V), "~d.~d.~d", [A, B, C])
	;	V = "0"
	).

card_json(C, Want, Ctx, Url, pairs(Fs)) :-
	(	nonvar(C), C = card(Name, Desc, Version, Skills, Os) -> true
	;	throw(error(type_error(a2a_card, C), Ctx))
	),
	llm:text_(Name, N, Ctx),
	llm:text_(Desc, D, Ctx),
	llm:text_(Version, V, Ctx),
	must_be(list, Skills),
	maplist(skill_json(Ctx), Skills, SJs),
	must_be(list, Os),
	(	memberchk(provider(Org, PUrl), Os) -> llm:text_(Org, Og, Ctx), llm:text_(PUrl, Pu, Ctx),
		Provider = [string("provider")-pairs([string("url")-string(Pu), string("organization")-string(Og)])]
	;	Provider = []
	),
	opt_text(documentation_url, "documentationUrl", Os, Ctx, Doc),
	opt_text(icon_url, "iconUrl", Os, Ctx, Icon),
	modes(input_modes, Os, Ctx, In),
	modes(output_modes, Os, Ctx, Out),
	(	Want == none -> Security = []
	;	Security = [
			string("securitySchemes")-pairs([string("bearer")-
				pairs([string("httpAuthSecurityScheme")-pairs([string("scheme")-string("Bearer")])])]),
			string("securityRequirements")-list([pairs([string("schemes")-
				pairs([string("bearer")-pairs([string("list")-list([])])])])])]
	),
	Interface = pairs([string("url")-string(Url), string("protocolBinding")-string("JSONRPC"),
		string("protocolVersion")-string("1.0")]),
	Caps = pairs([string("streaming")-boolean(true), string("pushNotifications")-boolean(false)]),
	append([[string("name")-string(N), string("description")-string(D),
		string("supportedInterfaces")-list([Interface])], Provider, [string("version")-string(V)], Doc,
		[string("capabilities")-Caps], Security, [string("defaultInputModes")-In, string("defaultOutputModes")-Out,
		string("skills")-list(SJs)], Icon], Fs).

skill_json(Ctx, S, pairs(Fs)) :-
	(	nonvar(S), S = skill(Id, Name, Desc, Tags, Examples) -> true
	;	throw(error(type_error(a2a_skill, S), Ctx))
	),
	llm:text_(Id, I, Ctx),
	llm:text_(Name, N, Ctx),
	llm:text_(Desc, D, Ctx),
	texts(Tags, Ctx, Ts),
	texts(Examples, Ctx, Es),
	(Es == [] -> EF = [] ; EF = [string("examples")-list(Es)]),
	append([string("id")-string(I), string("name")-string(N), string("description")-string(D),
		string("tags")-list(Ts)], EF, Fs).

texts(L, Ctx, Js) :-
	must_be(list, L),
	findall(string(Cs), (member(T, L), llm:text_(T, Cs, Ctx)), Js).

opt_text(Name, Key, Os, Ctx, F) :-
	functor(O, Name, 1),
	(	memberchk(O, Os) -> arg(1, O, T), llm:text_(T, Cs, Ctx), F = [string(Key)-string(Cs)]
	;	F = []
	).

modes(Name, Os, Ctx, list(Js)) :-
	functor(O, Name, 1),
	(memberchk(O, Os) -> arg(1, O, L) ; L = ["text/plain"]),
	texts(L, Ctx, Js).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% HTTP

% The card's GET is answered in the server's loop, and every other request on a thread of its own.

http_request(Srv, Request) :-
	memberchk(path(P0), Request),
	memberchk(method(Method), Request),
	(	mcp:text_chars(P0, "/.well-known/agent-card.json"), memberchk(Method, [get, head]) -> card_reply(Srv, Request)
	;	http_spawn(serve(Srv, Request), [])
	).

% The body comes as text, decoded already.

serve(Srv, Request) :-
	Srv = srv(_, Path, Want, Origins, MaxBody, _, _, _, _),
	memberchk(path(P0), Request),
	mcp:text_chars(P0, P),
	memberchk(method(Method), Request),
	(caller(Want, Request, C) -> Auth = ok(C) ; Auth = none),
	(memberchk(content_length(L), Request), integer(L) -> Len = L ; Len = none),
	(	P == "/.well-known/agent-card.json" ->
		drain(Request, Len),
		format("Status: 405 Method Not Allowed~nAllow: GET~nContent-type: text/plain~n~nGET only~n")
	;	P \== Path -> drain(Request, Len), throw(http_reply(not_found(P0)))
	;	memberchk(origin(O), Request), \+ (mcp:lower_text(a2a_serve/3, O, LO), mcp:allowed_origin(LO, Origins)) ->
		drain(Request, Len),
		throw(http_reply(forbidden(P0)))
	;	Auth == none ->
		drain(Request, Len),
		format("Status: 401 Unauthorized~nWWW-Authenticate: Bearer~nContent-type: text/plain~n~nunauthorized~n")
	;	Method \== post ->
		drain(Request, Len),
		format("Status: 405 Method Not Allowed~nAllow: POST~nContent-type: text/plain~n~nPOST only~n")
	;	Len == none ->
		format("Status: 411 Length Required~nContent-type: text/plain~n~nContent-Length required~n")
	;	Len > MaxBody ->
		drain(Request, Len),
		format("Status: 413 Content Too Large~nContent-type: text/plain~n~nrequest too large~n")
	;	Auth = ok(Caller),
		catch(http_read_data(Request, Body, [to(chars)]), E, true),
		(	var(E) -> rpc(Srv, Caller, Request, Body)
		;	E = unwind(_) -> throw(E)
		;	format("Status: 400 Bad Request~nContent-type: text/plain~n~nincomplete body~n")
		)
	).

% Up to 1 MB of a body refused is read and dropped first, as http_server/2 does before a 503: a socket closed with
% input unread is reset, and the client could lose the reply to it.

drain(Request, Len) :-
	(	integer(Len), Len > 0, memberchk(input(S), Request) ->
		N is min(Len, 1048576),
		catch((set_stream(S, timeout(0.5)), '$bread'(S, N, _)), _, true)
	;	true
	).

caller(none, _, local) :- !.
caller(Want, Request, Caller) :-
	memberchk(authorization(A), Request),
	mcp:text_chars(A, Got),
	member(W-Caller, Want),
	mcp:same_chars(Got, W),
	!.

% The ETag is the card's SHA-256, or its term_hash/2 where there is no SHA-256.

card_reply(Srv, Request) :-
	Srv = srv(_, Path, _, _, _, Card, Url0, _, _),
	endpoint(Url0, Path, Request, Url),
	copy_term(Card, card(Url, J)),
	once(phrase(json_chars(J), Cs)),
	(	catch(crypto_data_hash(Cs, H, [algorithm(sha256)]), _, fail) -> true
	;	term_hash(Cs, N), format(chars(H), "~16r", [N])
	),
	append(["\"", H, "\""], Tag),
	(	memberchk(if_none_match(V), Request), mcp:text_chars(V, Vs), Vs == Tag ->
		format("Status: 304 Not Modified~nETag: ~s~nCache-Control: max-age=300~n~n", [Tag])
	;	format("Content-type: application/json~nETag: ~s~nCache-Control: max-age=300~n~n~s", [Tag, Cs])
	).

endpoint(Url0, Path, Request, Url) :-
	(	Url0 \== none -> Url = Url0
	;	memberchk(protocol(Scheme), Request),
		memberchk(host(H), Request),
		memberchk(port(Port), Request),
		mcp:text_chars(H, Hs),
		format(chars(Url), "~w://~s:~w~s", [Scheme, Hs, Port, Path])
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% JSON-RPC

rpc(Srv, Caller, Request, Body) :-
	(	catch(phrase(json_chars(J), Body), _, fail) ->
		(	J = pairs(Ps), memberchk(string("jsonrpc")-string("2.0"), Ps), memberchk(string("id")-Id, Ps), id(Id),
			memberchk(string("method")-string(Method), Ps) ->
			(memberchk(string("params")-Params, Ps) -> true ; Params = pairs([])),
			catch(rpc_call(Srv, Caller, Request, Id, Method, Params), E, rpc_error(E, Id))
		;	(J = pairs(Ps), memberchk(string("id")-Id0, Ps), id(Id0) -> Id = Id0 ; Id = null),
			reply(error(Id, -32600, "Invalid Request"))
		)
	;	reply(error(null, -32700, "Parse error"))
	).

id(string(_)).
id(number(_)).
id(null).

% An error but A2A's own is printed and answered as an internal one; an abort and a stream's reply go on.

rpc_error(a2a_error(Code, Msg), Id) :- !, reply(error(Id, Code, Msg)).
rpc_error(unwind(W), _) :- !, throw(unwind(W)).
rpc_error(http_reply(R), _) :- !, throw(http_reply(R)).
rpc_error(E, Id) :- internal(E), reply(error(Id, -32603, "Internal error")).

rpc_call(Srv, Caller, Request, Id, Method, Params) :-
	(	memberchk(a2a_version(V), Request), mcp:text_chars(V, Vs), version_1_0(Vs) -> true
	;	throw(a2a_error(-32009, "Version not supported: this agent speaks A2A 1.0"))
	),
	(Params = pairs(Ps) -> true ; bad("params must be an object")),
	method(Method, Srv, Caller, Id, Ps).

% 1.0, or 1.0 with a patch number

version_1_0(Vs) :-
	append("1.0", Rest, Vs),
	(Rest == [] -> true ; Rest = ['.'|Ds], Ds \== [], maplist(mcp:digit, Ds)).

% A blocking SendMessage asks the bridge again each time it hears idle.

method("SendMessage", Srv, Caller, Id, Ps) :-
	!,
	send_params(Srv, Ps, Msg, HL, Now),
	bridge(Srv, send(Caller, Msg), R),
	(	Now == false, R = sent(snap(TId, _, _, _, _, _, _), Seq) ->
		settled(Srv, Caller, TId, Seq, Snap),
		answer(sent(Snap, Seq), Id, HL, send)
	;	answer(R, Id, HL, send)
	).
method("GetTask", Srv, Caller, Id, Ps) :-
	!,
	task_param(Ps, TId),
	history_length(Ps, HL),
	bridge(Srv, get(Caller, TId), R),
	answer(R, Id, HL, get).
method("ListTasks", Srv, Caller, Id, Ps) :-
	!,
	(	memberchk(string("contextId")-C, Ps), C \== null -> (C = string(Ctx0) -> true ; bad("contextId must be a string"))
	;	Ctx0 = []
	),
	(Ctx0 == [] -> Ctx = none ; Ctx = Ctx0),
	(	memberchk(string("status")-S, Ps), S \== null -> (state_in(S, State) -> true ; bad("Unknown status"))
	;	State = none
	),
	(	memberchk(string("pageSize")-N, Ps), N \== null ->
		(	N = number(Size), integer(Size), Size >= 1, Size =< 100 -> true
		;	bad("pageSize must be an integer from 1 to 100")
		)
	;	Size = 50
	),
	(	memberchk(string("pageToken")-T, Ps), T \== null, T \== string([]) ->
		(	T = string(Tok), catch(number_chars(Off, Tok), _, fail), integer(Off), Off >= 0 -> true
		;	bad("Invalid pageToken")
		)
	;	Off = 0
	),
	history_length(Ps, HL),
	(	memberchk(string("statusTimestampAfter")-A, Ps), A \== null ->
		(A = string(As), iso_parse(As, After) -> true ; bad("Invalid statusTimestampAfter"))
	;	After = none
	),
	(	memberchk(string("includeArtifacts")-I, Ps), I \== null ->
		(I = boolean(Arts) -> true ; bad("includeArtifacts must be a boolean"))
	;	Arts = false
	),
	bridge(Srv, list(Caller, Ctx, State, After, Off, Size, Arts), tasks(Total, Snaps)),
	maplist(task_json(HL), Snaps, Js),
	Next is Off + Size,
	(Next < Total -> number_chars(Next, NTok) ; NTok = []),
	reply(result(Id, pairs([string("tasks")-list(Js), string("nextPageToken")-string(NTok),
		string("pageSize")-number(Size), string("totalSize")-number(Total)]))).
method("CancelTask", Srv, Caller, Id, Ps) :-
	!,
	task_param(Ps, TId),
	bridge(Srv, cancel(Caller, TId), R),
	answer(R, Id, none, get).
method("SendStreamingMessage", Srv, Caller, Id, Ps) :-
	!,
	send_params(Srv, Ps, Msg, HL, _),
	bridge(Srv, send(Caller, Msg), R),
	(R = sent(Snap, Seq) -> stream(Srv, Caller, Id, HL, Snap, Seq) ; answer(R, Id, HL, send)).
method("SubscribeToTask", Srv, Caller, Id, Ps) :-
	!,
	task_param(Ps, TId),
	bridge(Srv, subscribe(Caller, TId), R),
	(R = sub(Snap, Seq) -> stream(Srv, Caller, Id, none, Snap, Seq) ; answer(R, Id, none, get)).
method(M, _, _, _, _) :-
	memberchk(M, ["CreateTaskPushNotificationConfig", "GetTaskPushNotificationConfig",
		"ListTaskPushNotificationConfigs", "DeleteTaskPushNotificationConfig"]),
	!,
	throw(a2a_error(-32003, "Push notifications are not supported")).
method("GetExtendedAgentCard", _, _, _, _) :-
	!,
	throw(a2a_error(-32007, "No extended agent card")).
method(_, _, _, _, _) :-
	throw(a2a_error(-32601, "Method not found")).

settled(Srv, Caller, TId, Seq, Snap) :-
	bridge(Srv, wait(Caller, TId, Seq), R),
	(	R = settled(Snap0) -> Snap = Snap0
	;	R == idle -> settled(Srv, Caller, TId, Seq, Snap)
	;	R = error(Code, M) -> throw(a2a_error(Code, M))
	).

% A stream: the task, then its changes as the bridge gives them, till one ends it, with a comment each time the bridge
% says idle. A client gone shows as an error on a write, which http_stream_reply/2 takes quietly.

stream(Srv, Caller, Id, HL, Snap, Seq) :-
	task_json(HL, Snap, J),
	http_stream_reply(stream_events(Srv, Caller, Id, Snap, J, Seq),
		[headers([content_type('text/event-stream'), cache_control('no-cache'), x_accel_buffering(no)])]).

stream_events(Srv, Caller, Id, snap(TId, Ctx, State, _, _, _, _), J, Seq, Out) :-
	sse(Out, result(Id, pairs([string("task")-J]))),
	flush_output(Out),
	(ends(State) -> true ; follow(Srv, Caller, Id, TId, Ctx, Seq, Out)).

follow(Srv, Caller, Id, TId, Ctx, Seen, Out) :-
	(catch(bridge(Srv, events(Caller, TId, Seen), R0), E, true) -> true ; E = failed),
	(	var(E) -> R = R0
	;	cancel_ball(E) -> throw(E)
	;	internal(E), R = error(-32603, "Internal error")
	),
	(	R == idle ->
		format(Out, ": keep-alive~n~n", []),
		flush_output(Out),
		follow(Srv, Caller, Id, TId, Ctx, Seen, Out)
	;	R = events(Evs, Seq) ->
		sse_events(Evs, Out, Id, TId, Ctx, End),
		(End == true -> true ; follow(Srv, Caller, Id, TId, Ctx, Seq, Out))
	;	R == ended -> true
	;	R = error(Code, M) -> sse(Out, error(Id, Code, M)), flush_output(Out)
	).

% The changes up to the first that ends the stream, End then true.

sse_events([], Out, _, _, _, false) :- flush_output(Out).
sse_events([Ev|Evs], Out, Id, TId, Ctx, End) :-
	event_json(Ev, TId, Ctx, J),
	sse(Out, result(Id, J)),
	(	Ev = status(State, _, _), ends(State) -> flush_output(Out), End = true
	;	sse_events(Evs, Out, Id, TId, Ctx, End)
	).

% An event is a whole JSON-RPC response, and an error's is named error.

sse(Out, R) :-
	reply_json(R, J),
	once(phrase(json_chars(J), Cs)),
	(R = error(_, _, _) -> format(Out, "event: error~n", []) ; true),
	format(Out, "data: ~s~n~n", [Cs]).

% A stream ends with the task, or when it asks for input, as the Python SDK's do.

ends(State) :- terminal(State), !.
ends(input_required).

cancel_ball(E) :- (E = unwind(_) ; actors:'$actor_cancel_ball'(E)), !.

% The bridge answers at once but for wait and events, which it answers within keep_alive(Secs), and cancel, within 2.

bridge(srv(B, _, _, _, _, _, _, _, KA), Req, R) :-
	T is KA + 60,
	actor_call(B, Req, R, T).

answer(sent(Snap, _), Id, HL, send) :- !, task_json(HL, Snap, J), reply(result(Id, pairs([string("task")-J]))).
answer(task(Snap), Id, HL, get) :- !, task_json(HL, Snap, J), reply(result(Id, J)).
answer(busy, _, _, _) :-
	!,
	format("Status: 503 Service Unavailable~nRetry-After: 1~nContent-type: text/plain~n~nToo many tasks~n").
answer(error(Code, M), Id, _, _) :- reply(error(Id, Code, M)).

reply(R) :-
	reply_json(R, J),
	once(phrase(json_chars(J), Cs)),
	format("Content-type: application/json~n~n~s", [Cs]).

reply_json(result(Id, R), pairs([string("jsonrpc")-string("2.0"), string("id")-Id, string("result")-R])).
reply_json(error(Id, Code, Msg), pairs([string("jsonrpc")-string("2.0"), string("id")-Id, string("error")-pairs(Fs)])) :-
	E = [string("code")-number(Code), string("message")-string(Msg)],
	(	reason(Code, Reason) ->
		Info = pairs([string("@type")-string("type.googleapis.com/google.rpc.ErrorInfo"),
			string("reason")-string(Reason), string("domain")-string("a2a-protocol.org"),
			string("metadata")-pairs([])]),
		append(E, [string("data")-list([Info])], Fs)
	;	Fs = E
	).

reason(-32001, "TASK_NOT_FOUND").
reason(-32002, "TASK_NOT_CANCELABLE").
reason(-32003, "PUSH_NOTIFICATION_NOT_SUPPORTED").
reason(-32004, "UNSUPPORTED_OPERATION").
reason(-32005, "CONTENT_TYPE_NOT_SUPPORTED").
reason(-32006, "INVALID_AGENT_RESPONSE").
reason(-32007, "EXTENDED_AGENT_CARD_NOT_CONFIGURED").
reason(-32008, "EXTENSION_SUPPORT_REQUIRED").
reason(-32009, "VERSION_NOT_SUPPORTED").

bad(Msg) :- throw(a2a_error(-32602, Msg)).

task_param(Ps, TId) :-
	(memberchk(string("id")-string(TId), Ps), TId \== [] -> true ; bad("id must be a non-empty string")).

history_length(Ps, HL) :-
	(	memberchk(string("historyLength")-H, Ps), H \== null ->
		(H = number(HL), integer(HL), HL >= 0 -> true ; bad("historyLength must be an integer from 0"))
	;	HL = none
	).

send_params(Srv, Ps, msg(MId, Parts, Ctx, TId), HL, Now) :-
	(memberchk(string("message")-pairs(Ms), Ps) -> true ; bad("message must be an object")),
	(	memberchk(string("messageId")-string(MId0), Ms), MId0 \== [] -> pack(MId0, MId)
	;	bad("messageId must be a non-empty string")
	),
	(memberchk(string("role")-string("ROLE_USER"), Ms) -> true ; bad("role must be ROLE_USER")),
	(	memberchk(string("parts")-list(PJs), Ms), PJs \== [] -> maplist(part_in, PJs, Parts)
	;	bad("parts must be a non-empty list")
	),
	(	Srv = srv(_, _, _, _, _, _, _, tools, _), member(P, Parts), functor(P, F, _), \+ memberchk(F, [text, data]) ->
		throw(a2a_error(-32005, "This agent takes text and data parts only"))
	;	true
	),
	opt_id("contextId", Ms, Ctx),
	opt_id("taskId", Ms, TId),
	(	memberchk(string("configuration")-pairs(Cs), Ps) ->
		history_length(Cs, HL),
		(	memberchk(string("returnImmediately")-R, Cs), R \== null ->
			(R = boolean(Now) -> true ; bad("returnImmediately must be a boolean"))
		;	Now = false
		)
	;	HL = none, Now = false
	).

opt_id(Key, Ms, V) :-
	(	memberchk(string(Key)-J, Ms), J \== null ->
		(J = string(Cs) -> true ; format(chars(E), "~s must be a string", [Key]), bad(E)),
		(Cs == [] -> V = none ; pack(Cs, V))
	;	V = none
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The bridge: a gen_server on a thread of its own, holding the tables
%
% st(Conf, Tasks, Contexts, Waiters, Live, Finished, NextPrune):
%	Tasks		Id -> t(Id, Ctx, Caller, Actor, State, Status, Time, ArtsR, HistR, Seq, Cancel, Log), Actor
%			a(Pid, Ref) till it ends, then none; ArtsR and HistR newest first, and each artifact's parts too,
%			so an append costs only its own parts; Seq counts its changes, and Log is log(N, Changes), the
%			latest N of them for streams, each Seq-Change, newest first
%	Contexts	Caller-Ctx -> cx(TurnsR, LastUsed), the turns of tools(Model, Tools), newest first
%	Waiters		w(Deadline, Id, From, Kind), the calls held, Kind wait(Seen), events(Seen) or cancel
%	Live		live(Ref, Pid, Id), a task actor running; one whose task is terminal is ending, and doesn't count
%			against max_tasks(N)
%	Finished	End-Id, oldest first

bridge(init(Conf, st(Conf, Tasks, Ctxs, [], [], [], Next))) :-
	empty_assoc(Tasks),
	empty_assoc(Ctxs),
	get_time(Now),
	Next is Now + 60.
bridge(call(Req, From, S0, Result)) :-
	get_time(Now),
	(	catch(request(Req, From, Now, S0, S1, Reply), E, (internal(E), fail)) -> true
	;	S1 = S0, Reply = error(-32603, "Internal error")
	),
	settle(Now, S1, S, T),
	(Reply == noreply -> Result = noreply(S, T) ; Result = reply(Reply, S, T)).
bridge(info(Msg, S0, noreply(S, T))) :-
	get_time(Now),
	(catch(info(Msg, Now, S0, S1), E, (internal(E), fail)) -> true ; S1 = S0),
	settle(Now, S1, S, T).
bridge(terminate(_, st(_, _, _, _, Live, _, _))) :-
	forall(member(live(_, Pid, _), Live), catch(actor_exit(Pid, kill), _, true)).

internal(E) :- format(user_error, "% a2a: ~q~n", [E]).

request(send(Caller, msg(MId, Parts, Ctx0, none)), _, Now, S0, S, Reply) :-
	!,
	S0 = st(Conf, Tasks0, Ctxs0, W, Live, Fin, NP),
	Conf = bc(Agent, Max, AskT, KeepN, _, _, _),
	findall(x, (member(live(_, _, L), Live), get_assoc(L, Tasks0, LT), arg(5, LT, LS), \+ terminal(LS)), Xs),
	length(Xs, N),
	(	N >= Max -> S = S0, Reply = busy
	;	(Ctx0 == none -> new_id(Ctx) ; Ctx = Ctx0),
		new_id(Id),
		actor_self(B),
		task_goal(Agent, B, Id, Ctx, Caller, Parts, AskT, Now, Ctxs0, Ctxs1, Goal),
		cap_contexts(KeepN, Ctxs1, Ctxs),
		(	catch(actor_spawn(Goal, Pid, [thread(true), monitor(Ref)]), E, (internal(E), fail)) ->
			T = t(Id, Ctx, Caller, a(Pid, Ref), submitted, none, Now, [], [message(MId, user, Parts)], 1, false,
				log(0, [])),
			put_assoc(Id, Tasks0, T, Tasks),
			S = st(Conf, Tasks, Ctxs, W, [live(Ref, Pid, Id)|Live], Fin, NP),
			snap(T, Snap),
			Reply = sent(Snap, 1)
		;	S = S0, Reply = error(-32603, "Could not start the task")
		)
	).
request(send(Caller, msg(MId, Parts, Ctx0, TId)), _, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, t(_, Ctx, _, Actor, State, _, _, ArtsR, HistR, Seq, Cancel, Log0)),
		(	Ctx0 \== none, Ctx0 \== Ctx -> S = S0, Reply = error(-32602, "contextId does not match the task's")
		;	terminal(State) -> S = S0, Reply = error(-32004, "The task has ended")
		;	State \== input_required -> S = S0, Reply = error(-32004, "The task is not waiting for input")
		;	Actor = a(Pid, _),
			maplist(user_part, Parts, UParts),
			actor_send(Pid, '$a2a_input'(UParts)),
			logged(status(working, none, Now), Seq, Log0, Seq1, Log),
			HistR1 = [message(MId, user, Parts)|HistR],
			T = t(TId, Ctx, Caller, Actor, working, none, Now, ArtsR, HistR1, Seq1, Cancel, Log),
			put_task(T, S0, S),
			snap(T, Snap),
			Reply = sent(Snap, Seq1)
		)
	).
request(get(Caller, TId), _, _, S, S, Reply) :-
	!,
	(task_of(S, Caller, TId, T) -> snap(T, Snap), Reply = task(Snap) ; Reply = error(-32001, "Task not found")).
request(list(Caller, Ctx, State, After, Off, Size, Arts), _, _, S, S, tasks(Total, Snaps)) :-
	!,
	S = st(_, Tasks, _, _, _, _, _),
	assoc_to_values(Tasks, Ts),
	findall(Time-T,
		(	member(T, Ts),
			T = t(_, C, Caller, _, St, _, Time, _, _, _, _, _),
			(Ctx == none -> true ; C == Ctx),
			(State == none -> true ; St == State),
			(After == none -> true ; Time >= After)
		),
		Ps),
	keysort(Ps, Asc),
	reverse(Asc, Desc),
	length(Desc, Total),
	length(Skip, Off),
	(append(Skip, Rest, Desc) -> true ; Rest = []),
	(length(Page, Size), append(Page, _, Rest) -> true ; Page = Rest),
	findall(Snap, (member(_-T, Page), snap(T, Snap0), list_snap(Arts, Snap0, Snap)), Snaps).
request(cancel(Caller, TId), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, T0),
		T0 = t(Id, Ctx, C, Actor, State, Status, Time, ArtsR, HistR, Seq, _, Log),
		(	terminal(State) -> S = S0, Reply = error(-32002, "The task has ended")
		;	Actor = a(Pid, _),
			catch(actor_exit(Pid, kill), _, true),
			put_task(t(Id, Ctx, C, Actor, State, Status, Time, ArtsR, HistR, Seq, true, Log), S0, S1),
			D is Now + 2,
			S1 = st(Conf, Tasks, Ctxs, W, Live, Fin, NP),
			S = st(Conf, Tasks, Ctxs, [w(D, TId, From, cancel)|W], Live, Fin, NP),
			Reply = noreply
		)
	).
request(wait(Caller, TId, Seen), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	hold(wait(Seen), TId, From, Now, S0, S),
		Reply = noreply
	).
request(subscribe(Caller, TId), _, _, S, S, Reply) :-
	!,
	(	\+ task_of(S, Caller, TId, _) -> Reply = error(-32001, "Task not found")
	;	task_of(S, Caller, TId, T), arg(5, T, State), terminal(State) -> Reply = error(-32004, "The task has ended")
	;	task_of(S, Caller, TId, T), snap(T, Snap), arg(10, T, Seq), Reply = sub(Snap, Seq)
	).
request(events(Caller, TId, Seen), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, T), news(T, Seen, R) -> S = S0, Reply = R
	;	hold(events(Seen), TId, From, Now, S0, S),
		Reply = noreply
	).

% A call held till the task changes, or for keep_alive(Secs).

hold(Kind, TId, From, Now, st(Conf, Tasks, Ctxs, W, Live, Fin, NP), S) :-
	arg(7, Conf, KA),
	D is Now + KA,
	S = st(Conf, Tasks, Ctxs, [w(D, TId, From, Kind)|W], Live, Fin, NP).

task_of(st(_, Tasks, _, _, _, _, _), Caller, Id, T) :-
	get_assoc(Id, Tasks, T),
	arg(3, T, Caller).

put_task(T, st(Conf, Tasks0, Ctxs, W, Live, Fin, NP), st(Conf, Tasks, Ctxs, W, Live, Fin, NP)) :-
	arg(1, T, Id),
	put_assoc(Id, Tasks0, T, Tasks).

% The goal of a task's actor, and for tools(Model, Tools) the context touched.

task_goal(goal(G), B, Id, Ctx, _, Parts, AskT, _, Ctxs, Ctxs, task_run(B, Id, Ctx, AskT, call(G, UParts))) :-
	maplist(user_part, Parts, UParts).
task_goal(tools(M, Opts, System, Tools), B, Id, Ctx, Caller, Parts, AskT, Now, Ctxs0, Ctxs, Goal) :-
	(get_assoc(Caller-Ctx, Ctxs0, cx(TurnsR, _)) -> true ; TurnsR = []),
	put_assoc(Caller-Ctx, Ctxs0, cx(TurnsR, Now), Ctxs),
	reverse(TurnsR, Turns),
	parts_text(Parts, Text),
	Goal = task_run(B, Id, Ctx, AskT, tools_turn(B, Id, M, Opts, System, Tools, Turns, Text)).

info('$a2a'(Id, Ev), Now, S0, S) :-
	!,
	(	S0 = st(_, Tasks, _, _, _, _, _), get_assoc(Id, Tasks, T0) -> event(Ev, Now, T0, S0, S)
	;	S = S0
	).
info(down(Ref, _, Why), Now, S0, S) :-
	!,
	S0 = st(Conf, Tasks, Ctxs, W, Live0, Fin, NP),
	(	select(live(Ref, _, Id), Live0, Live) ->
		S1 = st(Conf, Tasks, Ctxs, W, Live, Fin, NP),
		(	get_assoc(Id, Tasks, t(_, Ctx, C, _, State, Status, Time, ArtsR, HistR, Seq, Cancel, Log0)) ->
			(	terminal(State) ->
				put_task(t(Id, Ctx, C, none, State, Status, Time, ArtsR, HistR, Seq, Cancel, Log0), S1, S)
			;	Cancel == true ->
				logged(status(canceled, none, Now), Seq, Log0, Seq1, Log),
				put_task(t(Id, Ctx, C, none, canceled, none, Now, ArtsR, HistR, Seq1, Cancel, Log), S1, S2),
				finished(Id, Now, S2, S)
			;	format(chars(Cs), "The task ended without an answer: ~q", [Why]),
				agent_message(Cs, Msg),
				logged(status(failed, Msg, Now), Seq, Log0, Seq1, Log),
				put_task(t(Id, Ctx, C, none, failed, Msg, Now, ArtsR, [Msg|HistR], Seq1, Cancel, Log), S1, S2),
				finished(Id, Now, S2, S)
			)
		;	S = S1
		)
	;	S = S0
	).
info(_, _, S, S).

event(_, _, t(_, _, _, _, State, _, _, _, _, _, _, _), S, S) :-
	terminal(State),
	!.
event(status(State, Msg), Now, t(Id, Ctx, C, A, _, _, _, ArtsR, HistR0, Seq, Cancel, Log0), S0, S) :-
	!,
	(Msg == none -> HistR = HistR0 ; HistR = [Msg|HistR0]),
	logged(status(State, Msg, Now), Seq, Log0, Seq1, Log),
	put_task(t(Id, Ctx, C, A, State, Msg, Now, ArtsR, HistR, Seq1, Cancel, Log), S0, S).
event(artifact(AId, Name, Desc, Parts, Append0, Last), _, T0, S0, S) :-
	!,
	T0 = t(Id, Ctx, C, A, State, St, Time, ArtsR0, HistR, Seq, Cancel, Log0),
	reverse(Parts, PartsR),
	(	Append0 == true, append(Newer, [art(AId, N, D, PsR0)|Older], ArtsR0) ->
		append(PartsR, PsR0, PsR),
		append(Newer, [art(AId, N, D, PsR)|Older], ArtsR),
		Append = true
	;	ArtsR = [art(AId, Name, Desc, PartsR)|ArtsR0],
		Append = false
	),
	logged(artifact(art(AId, Name, Desc, Parts), Append, Last), Seq, Log0, Seq1, Log),
	put_task(t(Id, Ctx, C, A, State, St, Time, ArtsR, HistR, Seq1, Cancel, Log), S0, S).
event(turn(User, Reply), Now, t(_, Ctx, C, _, _, _, _, _, _, _, _, _), S0, S) :-
	!,
	S0 = st(Conf, Tasks, Ctxs0, W, Live, Fin, NP),
	Conf = bc(_, _, _, KeepN, _, Max, _),
	(get_assoc(C-Ctx, Ctxs0, cx(TurnsR0, _)) -> true ; TurnsR0 = []),
	recent_turns([assistant-Reply, user-User|TurnsR0], Max, 1000000, TurnsR1),
	put_assoc(C-Ctx, Ctxs0, cx(TurnsR1, Now), Ctxs1),
	cap_contexts(KeepN, Ctxs1, Ctxs),
	S = st(Conf, Tasks, Ctxs, W, Live, Fin, NP).
event(done(State, Msg), Now, t(Id, Ctx, C, A, _, _, _, ArtsR, HistR0, Seq, Cancel, Log0), S0, S) :-
	!,
	(Msg == none -> HistR = HistR0 ; HistR = [Msg|HistR0]),
	logged(status(State, Msg, Now), Seq, Log0, Seq1, Log),
	put_task(t(Id, Ctx, C, A, State, Msg, Now, ArtsR, HistR, Seq1, Cancel, Log), S0, S1),
	finished(Id, Now, S1, S).
event(_, _, _, S, S).

% A change counted and logged, the log cut back to the latest 100 when it reaches 200.

logged(Ch, Seq0, log(N0, Chs0), Seq, log(N, Chs)) :-
	Seq is Seq0 + 1,
	(	N0 < 199 -> N is N0 + 1, Chs = [Seq-Ch|Chs0]
	;	N = 100, length(Chs, 100), append(Chs, _, [Seq-Ch|Chs0])
	).

% A task in a terminal state goes on the finished list, from which the oldest beyond keep(N, _) are dropped.

finished(Id, Now, st(Conf, Tasks0, Ctxs, W, Live, Fin0, NP), st(Conf, Tasks, Ctxs, W, Live, Fin, NP)) :-
	Conf = bc(_, _, _, KeepN, _, _, _),
	append(Fin0, [Now-Id], Fin1),
	length(Fin1, N),
	Drop is max(0, N - KeepN),
	length(Old, Drop),
	append(Old, Fin, Fin1),
	foldl(drop_task, Old, Tasks0, Tasks).

drop_task(_-Id, Tasks0, Tasks) :-
	(del_assoc(Id, Tasks0, _, Tasks1) -> Tasks = Tasks1 ; Tasks = Tasks0).

% At most N contexts, those least recently used dropped first.

cap_contexts(N, Ctxs0, Ctxs) :-
	assoc_to_list(Ctxs0, L),
	length(L, Len),
	(	Len =< N -> Ctxs = Ctxs0
	;	findall(Last-K, member(K-cx(_, Last), L), Ks0),
		keysort(Ks0, Ks),
		Drop is Len - N,
		length(Old, Drop),
		append(Old, _, Ks),
		foldl(drop_task, Old, Ctxs0, Ctxs)
	).

% The newest turns, a user's and the reply a pair, at most Max pairs and Budget characters but for the newest pair.

recent_turns(Turns, Max, Budget, Kept) :- recent_turns_(Turns, Max, Budget, true, Kept).

recent_turns_([A-R, U-T|Ts], Max, Budget, First, [A-R, U-T|Kept]) :-
	Max > 0,
	length(R, NR),
	length(T, NT),
	B is Budget - NR - NT,
	(First == true ; B >= 0),
	!,
	Max1 is Max - 1,
	recent_turns_(Ts, Max1, B, false, Kept).
recent_turns_(_, _, _, _, []).

% After each message: the held calls that can be answered are, and once a minute, those finished tasks and idle
% contexts older than keep(_, Secs) are dropped, and the logs of tasks finished a minute ago or more; T is how long the
% bridge may wait for its next message.

settle(Now, st(Conf, Tasks0, Ctxs0, W0, Live, Fin0, NP0), st(Conf, Tasks, Ctxs, W, Live, Fin, NP), T) :-
	held(W0, Now, Tasks0, W),
	(	Now >= NP0 ->
		Conf = bc(_, _, _, _, KeepS, _, _),
		Cut is Now - KeepS,
		old_tasks(Fin0, Cut, Old, Fin),
		foldl(drop_task, Old, Tasks0, Tasks1),
		LogCut is Now - 60,
		foldl(drop_log(LogCut), Fin, Tasks1, Tasks),
		assoc_to_list(Ctxs0, Cxs0),
		exclude(idle_context(Cut), Cxs0, Cxs),
		list_to_assoc(Cxs, Ctxs),
		NP is Now + 60
	;	Tasks = Tasks0, Ctxs = Ctxs0, Fin = Fin0, NP = NP0
	),
	foldl(earliest, W, NP, D),
	T is max(0, D - Now).

old_tasks([End-Id|Fin0], Cut, [End-Id|Old], Fin) :- End < Cut, !, old_tasks(Fin0, Cut, Old, Fin).
old_tasks(Fin, _, [], Fin).

drop_log(Cut, End-Id, Tasks0, Tasks) :-
	(	End < Cut,
		get_assoc(Id, Tasks0, t(Id, Ctx, C, A, St, Msg, Time, ArtsR, HistR, Seq, Cancel, log(N, _))), N > 0 ->
		put_assoc(Id, Tasks0, t(Id, Ctx, C, A, St, Msg, Time, ArtsR, HistR, Seq, Cancel, log(0, [])), Tasks)
	;	Tasks = Tasks0
	).

idle_context(Cut, _-cx(_, Last)) :- Last < Cut.

earliest(w(D, _, _, _), D0, D1) :- D1 is min(D0, D).

held([], _, _, []).
held([W|Ws], Now, Tasks, Kept) :-
	W = w(D, Id, From, Kind),
	(	\+ get_assoc(Id, Tasks, _) -> actor_reply(From, error(-32001, "Task not found")), Kept = Kept1
	;	get_assoc(Id, Tasks, T), answered(Kind, T, D, Now, Reply) -> actor_reply(From, Reply), Kept = Kept1
	;	Kept = [W|Kept1]
	),
	held(Ws, Now, Tasks, Kept1).

% A wait is answered once the task has changed since Seen and is terminal or waiting for input, events once it has
% changed at all, and a cancel once the task is terminal; each when its time is up, otherwise.

answered(wait(Seen), T, D, Now, R) :-
	T = t(_, _, _, _, State, _, _, _, _, Seq, _, _),
	(	Seq > Seen, (terminal(State) ; State == input_required) -> snap(T, Snap), R = settled(Snap)
	;	Now >= D -> R = idle
	).
answered(events(Seen), T, D, Now, R) :-
	(	news(T, Seen, R0) -> R = R0
	;	Now >= D -> R = idle
	).
answered(cancel, T, D, Now, task(Snap)) :-
	arg(5, T, State),
	(terminal(State) ; Now >= D),
	!,
	snap(T, Snap).

terminal(completed).
terminal(failed).
terminal(canceled).
terminal(rejected).

snap(t(Id, Ctx, _, _, State, Status, Time, ArtsR, HistR, _, _, _), snap(Id, Ctx, State, Status, Time, Arts, Hist)) :-
	arts(ArtsR, Arts),
	reverse(HistR, Hist).

% The artifacts oldest first, each with its parts in order.

arts(ArtsR, Arts) :- foldl(art_in_order, ArtsR, [], Arts).

art_in_order(art(AId, N, D, PsR), Arts, [art(AId, N, D, Ps)|Arts]) :- reverse(PsR, Ps).

% The changes since Seen, from the log, or if it no longer reaches back that far, the whole artifacts and the status;
% ended for a terminal task with none.

news(T, Seen, R) :-
	T = t(_, _, _, _, State, Status, Time, ArtsR, _, Seq, _, log(_, Chs)),
	(	Seq > Seen ->
		(	since(Chs, Seen, none, [], Evs) -> true
		;	arts(ArtsR, Arts),
			maplist(whole_artifact, Arts, Evs0),
			append(Evs0, [status(State, Status, Time)], Evs)
		),
		R = events(Evs, Seq)
	;	terminal(State) -> R = ended
	).

whole_artifact(A, artifact(A, false, false)).

since([Q-Ch|Chs], Seen, _, Acc, Evs) :- Q > Seen, !, since(Chs, Seen, Q, [Ch|Acc], Evs).
since(_, Seen, Oldest, Evs, Evs) :- integer(Oldest), Oldest =:= Seen + 1.

list_snap(true, Snap, Snap).
list_snap(false, snap(Id, Ctx, State, Status, Time, _, Hist), snap(Id, Ctx, State, Status, Time, [], Hist)).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Task actors, each on a thread of its own, telling the bridge each change as '$a2a'(Id, Event)

task_run(B, Id, Ctx, AskT, Goal) :-
	nb_setval('$a2a_task', t(B, Id, Ctx, AskT)),
	nb_setval('$a2a_reply', none),
	nb_setval('$a2a_names', []),
	actor_send(B, '$a2a'(Id, status(working, none))),
	(catch(Goal, E, true) -> true ; E = '$a2a_failed'),
	outcome(E, AskT, Done),
	actor_send(B, '$a2a'(Id, Done)).

% A cancel unwinds the task, so it is thrown on.

outcome(E, _, done(completed, R)) :- var(E), !, nb_getval('$a2a_reply', R).
outcome(E, _, _) :- cancel_ball(E), !, throw(E).
outcome('$a2a_reject'(Msg), _, done(rejected, Msg)) :- !.
outcome('$a2a_failed', _, done(failed, Msg)) :- !, agent_message("The task's goal failed", Msg).
outcome('$a2a_no_reply', AskT, done(failed, Msg)) :-
	!,
	format(chars(Cs), "No reply came within ~w seconds", [AskT]),
	agent_message(Cs, Msg).
outcome(E, _, done(failed, Msg)) :-
	format(chars(Cs), "~q", [E]),
	agent_message(Cs, Msg).

tools_turn(B, Id, M, Opts, System, Tools, Turns, Text) :-
	(System == none -> Ms0 = Turns ; Ms0 = [system-System|Turns]),
	append(Ms0, [user-Text], Ms),
	llm_agent(Ms, M:Tools, Reply0, Opts),
	mcp:text_chars(Reply0, Reply1),
	pack(Reply1, Reply),
	pack(Text, Text1),
	actor_send(B, '$a2a'(Id, turn(Text1, Reply))),
	a2a_reply(Reply).

in_task(T, Ctx) :-
	(	catch(nb_getval('$a2a_task', T0), _, fail), nonvar(T0), T0 = t(_, _, _, _) -> T = T0
	;	throw(error(existence_error(a2a_task, self), Ctx))
	).

a2a_status(P) :-
	Ctx = a2a_status/1,
	in_task(t(B, Id, _, _), Ctx),
	parts_message(P, Ctx, Msg),
	actor_send(B, '$a2a'(Id, status(working, Msg))).

a2a_artifact(Name, Parts) :- a2a_artifact(Name, Parts, []).

a2a_artifact(Name, P, Opts) :-
	Ctx = a2a_artifact/3,
	in_task(t(B, Id, _, _), Ctx),
	llm:text_(Name, N, Ctx),
	parts_(P, Parts, Ctx),
	must_be(list, Opts),
	maplist(artifact_opt(Ctx), Opts),
	(memberchk(description(D0), Opts) -> llm:text_(D0, D1, Ctx), pack(D1, D) ; D = none),
	(memberchk(last_chunk(true), Opts) -> Last = true ; Last = false),
	nb_getval('$a2a_names', Names0),
	(	memberchk(append(true), Opts), memberchk(N-AId0, Names0) -> AId = AId0, Append = true
	;	new_id(AId),
		Append = false,
		(select(N-_, Names0, Names1) -> true ; Names1 = Names0),
		nb_setval('$a2a_names', [N-AId|Names1])
	),
	actor_send(B, '$a2a'(Id, artifact(AId, N, D, Parts, Append, Last))).

artifact_opt(Ctx, O) :- var(O), !, throw(error(instantiation_error, Ctx)).
artifact_opt(_, append(B)) :- (B == true ; B == false), !.
artifact_opt(_, last_chunk(B)) :- (B == true ; B == false), !.
artifact_opt(_, description(_)) :- !.
artifact_opt(Ctx, O) :- throw(error(domain_error(a2a_artifact_option, O), Ctx)).

a2a_ask(P, Reply) :-
	Ctx = a2a_ask/2,
	in_task(t(B, Id, _, AskT), Ctx),
	parts_message(P, Ctx, Msg),
	actor_send(B, '$a2a'(Id, status(input_required, Msg))),
	(AskT == infinite -> Opts = [] ; Opts = [timeout(AskT)]),
	(	actor_recv('$a2a_input'(R), Opts) -> Reply = R
	;	throw('$a2a_no_reply')
	).

a2a_task(Id, Ctx) :-
	in_task(t(_, Id0, Ctx0, _), a2a_task/2),
	Id = Id0,
	Ctx = Ctx0.

a2a_reply(P) :-
	Ctx = a2a_reply/1,
	in_task(_, Ctx),
	parts_message(P, Ctx, Msg),
	nb_setval('$a2a_reply', Msg).

a2a_reject(P) :-
	Ctx = a2a_reject/1,
	in_task(_, Ctx),
	parts_message(P, Ctx, Msg),
	throw('$a2a_reject'(Msg)).

parts_message(P, Ctx, message(MId, agent, Parts)) :-
	parts_(P, Parts, Ctx),
	new_id(MId).

agent_message(Cs, message(MId, agent, [text(Cs, [])])) :-
	new_id(MId).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Parts, kept as text(S, Opts), data(JSON, Opts), url(S, Opts) and raw(Bytes, Opts), their text packed as strings

parts_(P, _, Ctx) :- var(P), !, throw(error(instantiation_error, Ctx)).
parts_(P, Parts, Ctx) :-
	(	P = [_|_], maplist(compound, P) -> maplist(part_(Ctx), P, Parts)
	;	llm:text_(P, Cs, Ctx), pack(Cs, S), Parts = [text(S, [])]
	).

part_(Ctx, P, _) :- var(P), !, throw(error(instantiation_error, Ctx)).
part_(Ctx, text(T), text(S, [])) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S).
part_(Ctx, text(T, O), text(S, Os)) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S), part_opts(O, Ctx, Os).
part_(Ctx, data(J0), data(J, [])) :- !, json_(J0, Ctx), json_pack(J0, J).
part_(Ctx, data(J0, O), data(J, Os)) :- !, json_(J0, Ctx), json_pack(J0, J), part_opts(O, Ctx, Os).
part_(Ctx, url(U, O), url(S, Os)) :- !, llm:text_(U, Cs, Ctx), pack(Cs, S), part_opts(O, Ctx, Os).
part_(Ctx, raw(B, O), raw(S, Os)) :-
	!,
	llm:text_(B, Cs, Ctx),
	(maplist(byte_char, Cs) -> true ; throw(error(type_error(bytes, B), Ctx))),
	pack(Cs, S),
	part_opts(O, Ctx, Os).
part_(Ctx, P, _) :- throw(error(type_error(a2a_part, P), Ctx)).

byte_char(C) :- char_code(C, B), B < 256.

part_opts(O, Ctx, Os) :-
	must_be(list, O),
	maplist(part_opt(Ctx), O, Os).

part_opt(Ctx, O, _) :- var(O), !, throw(error(instantiation_error, Ctx)).
part_opt(Ctx, media_type(T), media_type(S)) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S).
part_opt(Ctx, filename(T), filename(S)) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S).
part_opt(Ctx, metadata(J0), metadata(J)) :-
	!,
	(nonvar(J0), J0 = pairs(_), json_(J0, Ctx) -> json_pack(J0, J) ; throw(error(type_error(json_object, J0), Ctx))).
part_opt(Ctx, O, _) :- throw(error(domain_error(a2a_part_option, O), Ctx)).

json_(J, Ctx) :- (json_term(J) -> true ; throw(error(type_error(json, J), Ctx))).

json_term(J) :- var(J), !, fail.
json_term(pairs(Ps)) :- !, is_list(Ps), maplist(json_pair, Ps).
json_term(list(Js)) :- !, is_list(Js), maplist(json_term, Js).
json_term(string(Cs)) :- !, llm:text_chars_(Cs, _).
json_term(number(N)) :- !, number(N).
json_term(boolean(B)) :- !, (B == true ; B == false).
json_term(null).

json_pair(K-V) :- nonvar(K), K = string(Cs), llm:text_chars_(Cs, _), json_term(V).

% Text as a packed string, a byte or so a character where a list takes a cell or more.

pack(Cs, S) :- format(string(S), "~s", [Cs]).

json_pack(string(Cs), string(S)) :- !, pack(Cs, S).
json_pack(pairs(Ps0), pairs(Ps)) :- !, maplist(json_pack_pair, Ps0, Ps).
json_pack(list(Js0), list(Js)) :- !, maplist(json_pack, Js0, Js).
json_pack(J, J).

json_pack_pair(K0-V0, K-V) :- json_pack(K0, K), json_pack(V0, V).

% As the goal sees them: text/1 and data/1 without options.

user_part(text(Cs, []), text(Cs)) :- !.
user_part(data(J, []), data(J)) :- !.
user_part(P, P).

% The text a model gets: text parts, and data parts as JSON, a line each.

parts_text(Parts, Text) :-
	findall(Cs, (member(P, Parts), part_text(P, Cs)), Css),
	lines(Css, Text).

part_text(text(Cs, _), Cs).
part_text(data(J, _), Cs) :- once(phrase(json_chars(J), Cs)).

lines([], []).
lines([L], L) :- !.
lines([L|Ls], Text) :- lines(Ls, T), append(L, ['\n'|T], Text).

part_in(pairs(Ps), Part) :-
	!,
	findall(K, (member(string(K)-_, Ps), memberchk(K, ["text", "raw", "url", "data"])), Ks),
	(Ks = [K] -> memberchk(string(K)-V, Ps) ; bad("A part must hold one of text, raw, url and data")),
	findall(O, (member(string(F)-V1, Ps), V1 \== null, part_field(F, V1, O)), Os),
	content(K, V, Os, Part).
part_in(_, _) :- bad("A part must be an object").

% A part's optional fields, refused if present with the wrong type.

part_field("mediaType", V, media_type(S)) :- !, (V = string(Cs) -> pack(Cs, S) ; bad("mediaType must be a string")).
part_field("filename", V, filename(S)) :- !, (V = string(Cs) -> pack(Cs, S) ; bad("filename must be a string")).
part_field("metadata", V, metadata(J)) :- !, (V = pairs(_) -> json_pack(V, J) ; bad("metadata must be an object")).

opt_in(string("mediaType")-string(Cs), media_type(Cs)).
opt_in(string("filename")-string(Cs), filename(Cs)).
opt_in(string("metadata")-pairs(Ps), metadata(pairs(Ps))).

content("text", string(Cs), Os, text(S, Os)) :- !, pack(Cs, S).
content("url", string(Cs), Os, url(S, Os)) :- !, pack(Cs, S).
content("raw", string(B64), Os, raw(S, Os)) :- !, (b64_decode(B64, Bs) -> pack(Bs, S) ; bad("raw must be base64")).
content("data", J0, Os, data(J, Os)) :- !, json_pack(J0, J).
content(K, _, _, _) :- format(chars(M), "~s must be a string", [K]), bad(M).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% A2A's JSON

task_json(HL, snap(Id, Ctx, State, Status, Time, Arts, Hist), pairs(Fs)) :-
	status_json(Id, Ctx, State, Status, Time, StJ),
	(Arts == [] -> AFs = [] ; maplist(artifact_json, Arts, AJs), AFs = [string("artifacts")-list(AJs)]),
	(	HL == none -> H = Hist
	;	length(Hist, N), Skip is max(0, N - HL), length(Pre, Skip), append(Pre, H, Hist)
	),
	(H == [] -> HFs = [] ; maplist(message_json(Id, Ctx), H, HJs), HFs = [string("history")-list(HJs)]),
	append([[string("id")-string(Id), string("contextId")-string(Ctx), string("status")-StJ], AFs, HFs], Fs).

status_json(Id, Ctx, State, Status, Time, pairs(Fs)) :-
	state_name(State, SN),
	iso_time(Time, TS),
	(Status == none -> SFs = [] ; message_json(Id, Ctx, Status, MJ), SFs = [string("message")-MJ]),
	append([string("state")-string(SN)|SFs], [string("timestamp")-string(TS)], Fs).

% A stream's change, as statusUpdate or artifactUpdate, append and lastChunk left out when false.

event_json(status(State, Status, Time), Id, Ctx, pairs([string("statusUpdate")-pairs([string("taskId")-string(Id),
		string("contextId")-string(Ctx), string("status")-StJ])])) :-
	status_json(Id, Ctx, State, Status, Time, StJ).
event_json(artifact(Art, Append, Last), Id, Ctx, pairs([string("artifactUpdate")-pairs(Fs)])) :-
	artifact_json(Art, AJ),
	(Append == true -> AFs = [string("append")-boolean(true)] ; AFs = []),
	(Last == true -> LFs = [string("lastChunk")-boolean(true)] ; LFs = []),
	append([[string("taskId")-string(Id), string("contextId")-string(Ctx), string("artifact")-AJ], AFs, LFs], Fs).

message_json(Id, Ctx, message(MId, Role, Parts), pairs([string("messageId")-string(MId), string("contextId")-string(Ctx),
		string("taskId")-string(Id), string("role")-string(R), string("parts")-list(Js)])) :-
	(Role == user -> R = "ROLE_USER" ; R = "ROLE_AGENT"),
	maplist(part_json, Parts, Js).

artifact_json(art(AId, Name, Desc, Parts), pairs(Fs)) :-
	(Name == none -> NFs = [] ; NFs = [string("name")-string(Name)]),
	(Desc == none -> DFs = [] ; DFs = [string("description")-string(Desc)]),
	maplist(part_json, Parts, Js),
	append([[string("artifactId")-string(AId)], NFs, DFs, [string("parts")-list(Js)]], Fs).

part_json(text(Cs, Os), pairs([string("text")-string(Cs)|Fs])) :- opts_json(Os, Fs).
part_json(data(J, Os), pairs([string("data")-J|Fs])) :- opts_json(Os, Fs).
part_json(url(Cs, Os), pairs([string("url")-string(Cs)|Fs])) :- opts_json(Os, Fs).
part_json(raw(Bs, Os), pairs([string("raw")-string(B64)|Fs])) :- b64_encode(Bs, B64), opts_json(Os, Fs).

opts_json(Os, Fs) :- findall(F, (member(O, Os), opt_in(F, O)), Fs).

state_name(submitted, "TASK_STATE_SUBMITTED").
state_name(working, "TASK_STATE_WORKING").
state_name(input_required, "TASK_STATE_INPUT_REQUIRED").
state_name(auth_required, "TASK_STATE_AUTH_REQUIRED").
state_name(completed, "TASK_STATE_COMPLETED").
state_name(failed, "TASK_STATE_FAILED").
state_name(canceled, "TASK_STATE_CANCELED").
state_name(rejected, "TASK_STATE_REJECTED").

% A state asked for, by name or by the proto's number; unspecified is none.

state_in(string("TASK_STATE_UNSPECIFIED"), none) :- !.
state_in(number(0), none) :- !.
state_in(string(Cs), State) :- state_name(State, Cs), !.
state_in(number(N), State) :- integer(N), nth1(N, [submitted, working, completed, failed, canceled, input_required, rejected, auth_required], State).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Ids, times and base64

% 128 random bits, as hex in a packed string.

new_id(S) :-
	crypto_n_random_bytes(16, Bs),
	hex_of(Bs, Cs),
	pack(Cs, S).

hex_of([], []).
hex_of([B|Bs], [H, L|Cs]) :-
	Hi is B >> 4,
	Lo is B /\ 15,
	hex_digit(Hi, H),
	hex_digit(Lo, L),
	hex_of(Bs, Cs).

hex_digit(N, C) :- (N < 10 -> K is 0'0 + N ; K is 0'a + N - 10), char_code(C, K).

% ISO 8601 in UTC, to the millisecond, as A2A's timestamps are.

iso_time(T, Cs) :-
	S is truncate(T),
	Ms is truncate((T - S) * 1000),
	posix_gmtime(S, TM),
	posix_strftime("%Y-%m-%dT%H:%M:%S", Ds, TM),
	format(chars(Cs), "~s.~|~`0t~d~3+Z", [Ds, Ms]).

% RFC 3339 back to seconds since the epoch.

iso_parse(Cs, T) :- phrase(iso(T), Cs).

iso(T) -->
	digits(4, Y), "-", digits(2, Mo), "-", digits(2, D), [Sep], { memberchk(Sep, ['T', t, ' ']) },
	digits(2, H), ":", digits(2, Mi), ":", digits(2, S), fraction(F), zone(Z),
	{ Mo >= 1, Mo =< 12, D >= 1, D =< 31, H =< 23, Mi =< 59, S =< 60 },
	{ days_from_civil(Y, Mo, D, Days), T is Days * 86400 + H * 3600 + Mi * 60 + S + F - Z }.

digits(N, V) --> { length(Ds, N) }, Ds, { maplist(mcp:digit, Ds), number_chars(V, Ds) }.

fraction(F) --> ".", !, fraction_digits(Ds), { Ds \== [], number_chars(F, ['0', '.'|Ds]) }.
fraction(0) --> [].

fraction_digits([D|Ds]) --> [D], { mcp:digit(D) }, !, fraction_digits(Ds).
fraction_digits([]) --> [].

zone(0) --> [Z], { memberchk(Z, ['Z', z]) }, !.
zone(Z) --> "+", !, offset(Z).
zone(Z) --> "-", offset(Z0), { Z is -Z0 }.

offset(Z) --> digits(2, H), ":", digits(2, M), { Z is H * 3600 + M * 60 }.

days_from_civil(Y0, M, D, Days) :-
	(M =< 2 -> Y is Y0 - 1 ; Y = Y0),
	Era is Y div 400,
	Yoe is Y - Era * 400,
	Mp is (M + 9) mod 12,
	Doy is (153 * Mp + 2) // 5 + D - 1,
	Doe is Yoe * 365 + Yoe // 4 - Yoe // 100 + Doy,
	Days is Era * 146097 + Doe - 719468.

% base64/3 encodes text as UTF-8, so bytes have their own: in, the standard or URL-safe alphabet, padded or not.

b64_encode(Cs, Out) :-
	maplist(char_code, Cs, Bs),
	b64e(Bs, Out).

b64e([], []).
b64e([A], [W, X, '=', '=']) :- !, N is A << 16, b64_4(N, W, X, _, _).
b64e([A, B], [W, X, Y, '=']) :- !, N is (A << 16) \/ (B << 8), b64_4(N, W, X, Y, _).
b64e([A, B, C|Bs], [W, X, Y, Z|Out]) :- N is (A << 16) \/ (B << 8) \/ C, b64_4(N, W, X, Y, Z), b64e(Bs, Out).

b64_4(N, W, X, Y, Z) :-
	I is N >> 18, b64_char(I, W),
	J is (N >> 12) /\ 63, b64_char(J, X),
	K is (N >> 6) /\ 63, b64_char(K, Y),
	L is N /\ 63, b64_char(L, Z).

b64_char(I, C) :-
	(	I < 26 -> K is 0'A + I
	;	I < 52 -> K is 0'a + I - 26
	;	I < 62 -> K is 0'0 + I - 52
	;	I =:= 62 -> K = 0'+
	;	K = 0'/
	),
	char_code(C, K).

b64_decode(In, Out) :-
	(append(Cs, ['=', '='], In) -> true ; append(Cs, ['='], In) -> true ; Cs = In),
	maplist(b64_value, Cs, Vs),
	b64d(Vs, Bs),
	maplist(code_char, Bs, Out).

code_char(B, C) :- char_code(C, B).

b64_value(C, V) :-
	char_code(C, K),
	(	K >= 0'A, K =< 0'Z -> V is K - 0'A
	;	K >= 0'a, K =< 0'z -> V is K - 0'a + 26
	;	K >= 0'0, K =< 0'9 -> V is K - 0'0 + 52
	;	(K =:= 0'+ ; K =:= 0'-) -> V = 62
	;	(K =:= 0'/ ; K =:= 0'_) -> V = 63
	).

b64d([], []).
b64d([A, B], [X]) :- !, X is ((A << 2) \/ (B >> 4)) /\ 255.
b64d([A, B, C], [X, Y]) :- !, N is (A << 12) \/ (B << 6) \/ C, X is N >> 10, Y is (N >> 2) /\ 255.
b64d([A, B, C, D|Vs], [X, Y, Z|Bs]) :-
	N is (A << 18) \/ (B << 12) \/ (C << 6) \/ D,
	X is N >> 16,
	Y is (N >> 8) /\ 255,
	Z is N /\ 255,
	b64d(Vs, Bs).
