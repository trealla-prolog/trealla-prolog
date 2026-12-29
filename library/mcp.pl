:- module(mcp, [mcp_serve/3]).

% Prolog tools for MCP (Model Context Protocol) hosts, such as Claude Desktop, IDEs and agent frameworks
%
%	weather(pairs(Ps), Result) :- memberchk(string("city")-string(C), Ps), forecast(C, Result).
%
%	main :- mcp_serve(stdio, [tool(weather, "Weather in a city",
%		'{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather)], []).
%
% mcp_serve(+Transport, +Tools, +Options) serves Tools till the host closes stdin, for stdio, or till
% http_stop_server/2, for http(Port). Tools are those llm_agent/4 takes, each tool(Name, Description, Schema,
% Goal), so one list serves both; each call is call(Goal, Args, Result), Args the host's arguments as a
% json_chars//1 term, checked against Schema first, and Result text or a json_chars//1 term. Goal runs in user
% unless qualified, or Tools given as Module:Tools. Arguments that don't fit, and a tool that fails, raises an error
% or gives any other Result, give a result marked isError, which the host shows the model; an unknown tool is a
% protocol error (-32602).
% Any other ball ends a stdio server, as it would end the program, and is a 500 over HTTP.
%
% A gateway is a trust boundary: its hosts get whatever its tools do, so it serves only the tools listed.
%
% Hosts of both eras are served. Legacy ones (2024-11-05 to 2025-11-25) agree a version by initialize. Modern ones
% (2026-07-28) name it in each request's _meta, with their capabilities, and may ask server/discover what is served;
% their results carry resultType, the serverInfo in _meta, and ttlMs 0 with cacheScope private on lists. A request
% naming a version not answered here gets -32022 with the versions that are.
%
% stdio, where the host starts tpl: a JSON-RPC message a line each way. stdout carries the protocol alone, so
% user_output is stderr while it serves, for every thread: what tools and actors write goes there.
%
% http(Port), the Streamable HTTP transport without streams: POST a message to path(Path), '/mcp' by default, and
% get its answer as JSON, or 202 for a notification; other methods get 405. It listens on 127.0.0.1 only, unless
% token(Token) is given, which every request must then present as Authorization: Bearer Token, and then on every
% address. A request with an Origin header is refused (403) unless it is a loopback one or listed in
% origins(Origins), against DNS rebinding, and one naming an MCP-Protocol-Version not answered here gets 400. A
% modern request must also carry Mcp-Method, Mcp-Name for tools/call, and Mcp-Param-H for each argument whose
% schema property has "x-mcp-header": H, each matching the body, or get 400 with -32020; its unknown methods are 404.
% Each POST is read and answered on a thread of its own with http_spawn/2, so a slow tool or client holds up no other
% request, and tools may run at once, each with the globals of its own thread; max_spawned(N) bounds them, 100 unless
% given, one more getting 503. ssl(SSL), timeout(Secs), max_spawned(N) and started(Goal) go to http_server/2, Goal
% run where the tools are.
%
% Other options: name(Name) and version(Version) for serverInfo, tpl and its version by default, and
% instructions(Text) for the host. Any not named here raises domain_error(mcp_option, Option); over stdio, those for
% HTTP have no effect.

:- use_module(library(lists)).
:- use_module(library(json)).
:- use_module(library(llm)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_client)).

% The protocol versions answered, newest first: modern ones named on each request, legacy ones agreed by initialize,
% which gives the newest legacy one to a client asking for another.

modern_version("2026-07-28").

legacy_version("2025-11-25").
legacy_version("2025-06-18").
legacy_version("2025-03-26").
legacy_version("2024-11-05").

protocol_version(V) :- modern_version(V).
protocol_version(V) :- legacy_version(V).

supported(Vs) :- findall(string(V), protocol_version(V), Vs).

mcp_serve(Transport, MTools, Options) :-
	Ctx = mcp_serve/3,
	must_be(list, Options),
	maplist(known_option(Ctx, mcp_option, [instructions/1, max_spawned/1, name/1, origins/1, path/1, ssl/1, started/1,
		timeout/1, token/1, version/1]), Options),
	strip_module(MTools, M0, Tools),
	(atom(M0) -> M = M0 ; M = user),
	must_be(list, Tools),
	maplist(listed(Ctx), Tools, Listed),
	server_info(Options, Ctx, Info),
	S = server(M, Tools, Listed, Info),
	(	var(Transport) -> throw(error(instantiation_error, Ctx))
	;	Transport == stdio -> serve_stdio(S)
	;	Transport = http(Port) -> serve_http(Port, S, Options, Ctx)
	;	throw(error(domain_error(mcp_transport, Transport), Ctx))
	).

% Any option but Known's is an error: a misspelt token(Token) would leave the server open. library(a2a) uses it too.

known_option(Ctx, Type, Known, O) :-
	(	var(O) -> throw(error(instantiation_error, Ctx))
	;	callable(O), functor(O, N, A), memberchk(N/A, Known) -> true
	;	throw(error(domain_error(Type, O), Ctx))
	).

% A tool as tools/list gives it, checked as llm_agent/4 checks it.

listed(Ctx, T, pairs([string("name")-string(Ns), string("description")-string(Ds), string("inputSchema")-S])) :-
	(	nonvar(T), T = tool(Name, Desc, Schema, _) -> true
	;	throw(error(type_error(tool, T), Ctx))
	),
	must_be(atom, Name),
	atom_chars(Name, Ns),
	llm:text_(Desc, Ds, Ctx),
	llm:schema_(Schema, S, Ctx).

server_info(Os, Ctx, info(Name, Version, Instructions)) :-
	(	memberchk(name(N), Os) -> llm:text_(N, Name, Ctx) ; Name = "tpl" ),
	(	memberchk(version(V), Os) -> llm:text_(V, Version, Ctx)
	;	current_prolog_flag(version_data, trealla(A, B, C, _)) -> format(chars(Version), "~d.~d.~d", [A, B, C])
	;	Version = "0"
	),
	(	memberchk(instructions(I), Os) -> llm:text_(I, Instructions, Ctx) ; Instructions = none ).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Messages

% answer(+S, +Text, -Reply): the reply to a message as text, a json_chars//1 term, or none for a notification or a
% batch of them. A reply is result(Id, Result), error(Id, Code, Message, Data, Status), Data none or JSON and Status
% the HTTP one, or list(Replies).

answer(S, Cs, Reply) :-
	(	json_in(Cs, J) -> handle(S, J, Reply)
	;	Reply = error(null, -32700, "Parse error", none, 200)
	).

% Text as JSON, which must be UTF-8: a byte that is no part of a character is written as the one it is in Latin-1

json_in(Cs, J) :-
	catch((format(string(S), "~s", [Cs]), S == Cs, phrase(json_chars(J), Cs)), _, fail).

handle(S, list(Ms), Reply) :-
	!,
	(	Ms == [] -> Reply = error(null, -32600, "Invalid Request", none, 200)
	;	findall(R, (member(M, Ms), message(S, M, R), R \== none), Rs),
		(Rs == [] -> Reply = none ; Reply = list(Rs))
	).
handle(S, J, Reply) :-
	message(S, J, Reply).

message(S, pairs(Ps), Reply) :-
	memberchk(string("method")-string(Method), Ps),
	!,
	(memberchk(string("params")-Params, Ps) -> true ; Params = pairs([])),
	(	memberchk(string("id")-Id, Ps) ->
		era(Params, Era),
		catch(request(Era, Method, Params, S, Result), mcp_error(Code, Msg, Data, Status), true),
		(var(Code) -> Reply = result(Id, Result) ; Reply = error(Id, Code, Msg, Data, Status))
	;	Reply = none
	).
message(_, pairs(Ps), none) :-
	memberchk(string("id")-_, Ps),
	(memberchk(string("result")-_, Ps) ; memberchk(string("error")-_, Ps)),
	!.
message(_, _, error(null, -32600, "Invalid Request", none, 200)).

% A request is modern, answered on its own as 2026-07-28 has it, when its _meta names a version not a legacy one.

era(Params, Era) :-
	(	meta_version(Params, V, Ms), \+ (V = string(Cs), legacy_version(Cs)) -> Era = modern(V, Ms)
	;	Era = legacy
	).

meta_version(pairs(Ps), V, Ms) :-
	memberchk(string("_meta")-pairs(Ms), Ps),
	memberchk(string("io.modelcontextprotocol/protocolVersion")-V, Ms).

request(legacy, Method, Params, S, pairs(Fs)) :-
	legacy_request(Method, Params, S, Fs).
request(modern(V, Ms), Method, Params, S, pairs(Fs)) :-
	modern_meta(V, Ms),
	modern_request(Method, Params, S, Fs0),
	S = server(_, _, _, info(Name, Version, _)),
	Info = pairs([string("io.modelcontextprotocol/serverInfo")-
		pairs([string("name")-string(Name), string("version")-string(Version)])]),
	append([string("resultType")-string("complete")|Fs0], [string("_meta")-Info], Fs).

modern_meta(V, Ms) :-
	(	V = string(Cs) -> true
	;	throw(mcp_error(-32602, "io.modelcontextprotocol/protocolVersion is not a string", none, 400))
	),
	(	modern_version(Cs) -> true
	;	unsupported(V)
	),
	(	memberchk(string("io.modelcontextprotocol/clientCapabilities")-pairs(_), Ms) -> true
	;	throw(mcp_error(-32602, "Missing io.modelcontextprotocol/clientCapabilities in _meta", none, 400))
	).

unsupported(V) :-
	supported(Vs),
	throw(mcp_error(-32022, "Unsupported protocol version",
		pairs([string("supported")-list(Vs), string("requested")-V]), 400)).

legacy_request("initialize", Params, server(_, _, _, info(Name, Version, Instructions)), Fs) :-
	!,
	(	Params = pairs(Ps), memberchk(string("protocolVersion")-string(Asked), Ps), legacy_version(Asked) -> V = Asked
	;	once(legacy_version(V))
	),
	capabilities(C),
	instructions(Instructions, I),
	append([string("protocolVersion")-string(V), string("capabilities")-C,
		string("serverInfo")-pairs([string("name")-string(Name), string("version")-string(Version)])], I, Fs).
legacy_request("ping", _, _, []) :- !.
legacy_request("tools/list", _, server(_, _, Listed, _), [string("tools")-list(Listed)]) :- !.
legacy_request("tools/call", Params, S, Fs) :- !, tool_call(Params, S, Fs).
legacy_request(_, _, _, _) :-
	throw(mcp_error(-32601, "Method not found", none, 200)).

% A list result may be cached by its client for ttlMs, here none, as the tools may change when the server restarts.

modern_request("server/discover", _, server(_, _, _, info(_, _, Instructions)), Fs) :-
	!,
	supported(Vs),
	capabilities(C),
	instructions(Instructions, I),
	append([string("supportedVersions")-list(Vs), string("capabilities")-C|I], Cache, Fs),
	cache(Cache).
modern_request("tools/list", _, server(_, _, Listed, _), [string("tools")-list(Listed)|Cache]) :- !, cache(Cache).
modern_request("tools/call", Params, S, Fs) :- !, tool_call(Params, S, Fs).
modern_request(_, _, _, _) :-
	throw(mcp_error(-32601, "Method not found", none, 404)).

capabilities(pairs([string("tools")-pairs([string("listChanged")-boolean(false)])])).

cache([string("ttlMs")-number(0), string("cacheScope")-string("private")]).

instructions(none, []) :- !.
instructions(Text, [string("instructions")-string(Text)]).

tool_call(Params, server(M, Tools, _, _), Fs) :-
	(	Params = pairs(Ps), memberchk(string("name")-string(Ns), Ps) -> true
	;	throw(mcp_error(-32602, "Missing tool name", none, 200))
	),
	(memberchk(string("arguments")-Args, Ps) -> true ; Args = pairs([])),
	atom_chars(Name, Ns),
	llm:tool_run_(M, Tools, mcp_serve/3, Name, Args, Status, Content),
	(	Status == no_tool -> format(chars(Msg), "Unknown tool: ~s", [Ns]), throw(mcp_error(-32602, Msg, none, 200))
	;	true
	),
	text_chars(Content, Cs),
	Text = list([pairs([string("type")-string("text"), string("text")-string(Cs)])]),
	(	Status = ok(R) ->
		(R = pairs(_) -> Structured = [string("structuredContent")-R] ; Structured = []),
		append([string("content")-Text|Structured], [string("isError")-boolean(false)], Fs)
	;	Fs = [string("content")-Text, string("isError")-boolean(true)]
	).

% A reply as a json_chars//1 term.

reply_json(result(Id, R), pairs([string("jsonrpc")-string("2.0"), string("id")-Id, string("result")-R])).
reply_json(error(Id, Code, Msg, Data, _), pairs([string("jsonrpc")-string("2.0"), string("id")-Id,
		string("error")-pairs([string("code")-number(Code), string("message")-string(Msg)|D])])) :-
	(Data == none -> D = [] ; D = [string("data")-Data]).
reply_json(list(Rs), list(Js)) :-
	maplist(reply_json, Rs, Js).

reply_text(Reply, Cs) :-
	reply_json(Reply, J),
	phrase(json_chars(J), Cs).

text_chars(T, Cs) :-
	(atom(T) -> atom_chars(T, Cs) ; format(chars(Cs), "~s", [T])).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% stdio

% The protocol goes to the stream user_output names, which gets the alias back after, and the current output too:
% once, so the cleanup runs as the host closes stdin, not when a choicepoint left is cut.

serve_stdio(S) :-
	current_output(Cur),
	(stream_property(Out, alias(user_output)) -> true ; Out = Cur),
	setup_call_cleanup(
		(set_stream(user_error, alias(user_output)), set_output(user_error)),
		once(stdio_loop(S, Out)),
		(set_stream(Out, alias(user_output)), set_output(Cur))).

stdio_loop(S, Out) :-
	read_line_to_string(user_input, L),
	(	L == end_of_file -> true
	;	(	llm:blank_(L) -> true
		;	answer(S, L, Reply),
			(	Reply == none -> true
			;	reply_text(Reply, Cs),
				format(Out, "~s~n", [Cs]),
				flush_output(Out)
			)
		),
		stdio_loop(S, Out)
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% HTTP

serve_http(Port, S, Os, Ctx) :-
	S = server(M, _, _, _),
	must_be(integer, Port),
	(	memberchk(token(T), Os) -> llm:text_(T, Ts, Ctx), append("Bearer ", Ts, Want), Bind = Port
	;	Want = none, Bind = '127.0.0.1':Port
	),
	(memberchk(path(P0), Os) -> llm:text_(P0, Path, Ctx) ; Path = "/mcp"),
	(memberchk(origins(Origins0), Os) -> must_be(list, Origins0), maplist(lower_text(Ctx), Origins0, Origins) ; Origins = []),
	findall(O, (member(O0, Os), passed(M, O0, O)), Passed),
	http_server(mcp:http_request(S, Path, Want, Origins), [port(Bind)|Passed]).

passed(_, ssl(X), ssl(X)).
passed(_, timeout(X), timeout(X)).
passed(_, max_spawned(X), max_spawned(X)).
passed(M, started(G), started(Q)) :- (nonvar(G), G = _:_ -> Q = G ; Q = M:G).

lower_text(Ctx, T, L) :-
	llm:text_(T, Cs, Ctx),
	maplist(lower_char, Cs, L).

% Origins are ASCII, hosts being punycode.

lower_char(C, L) :-
	(	C @>= 'A', C @=< 'Z' -> char_code(C, X), Y is X + 32, char_code(L, Y) ; L = C ).

digit(D) :- D @>= '0', D @=< '9'.

http_request(S, Path, Want, Origins, Request) :-
	memberchk(path(P), Request),
	(text_chars(P, PCs), PCs == Path -> true ; throw(http_reply(not_found(P)))),
	(	memberchk(origin(O), Request), \+ (lower_text(mcp_serve/3, O, LO), allowed_origin(LO, Origins)) ->
		throw(http_reply(forbidden(P)))
	;	true
	),
	(	Want \== none, \+ (memberchk(authorization(A), Request), text_chars(A, Got0), bearer(Got0, Got), same_chars(Got, Want)) ->
		format("Status: 401 Unauthorized~nWWW-Authenticate: Bearer~nContent-type: text/plain~n~nunauthorized~n")
	;	memberchk(method(post), Request) -> http_spawn(post_reply(S, Request), [])
	;	format("Status: 405 Method Not Allowed~nAllow: POST~nContent-type: text/plain~n~nPOST only~n")
	).

post_reply(S, Request) :-
	http_read_data(Request, Body, [to(chars)]),
	(json_in(Body, J) -> true ; J = none),
	catch((http_check(S, Request, J), E = none), mcp_error(C, M, D, St), E = error(C, M, D, St)),
	(	E = error(C, M, D, St) ->
		(J = pairs(Ps), memberchk(string("id")-Id, Ps) -> true ; Id = null),
		Reply = error(Id, C, M, D, St)
	;	J == none -> Reply = error(null, -32700, "Parse error", none, 200)
	;	handle(S, J, Reply)
	),
	(	Reply == none -> format("Status: 202 Accepted~n~n")
	;	reply_text(Reply, Cs),
		(Reply = error(_, _, _, _, 400) -> format("Status: 400 Bad Request~n") ; true),
		(Reply = error(_, _, _, _, 404) -> format("Status: 404 Not Found~n") ; true),
		format("Content-type: application/json~n~n~s", [Cs])
	).

% The MCP-Protocol-Version header must name a version answered here and agree with the body, which a modern request
% names it in, with its method and what else it names in headers too; legacy clients before 2025-06-18 send none.

http_check(S, Request, J) :-
	(header(Request, mcp_protocol_version, Hv) -> true ; Hv = none),
	(	Hv == none -> true
	;	protocol_version(Hv) -> true
	;	unsupported(string(Hv))
	),
	(	J = pairs(Ps), memberchk(string("method")-string(_), Ps), memberchk(string("id")-_, Ps) ->
		(memberchk(string("params")-Params, Ps) -> true ; Params = pairs([])),
		(	meta_version(Params, Bv, _), \+ (Bv = string(Cs), legacy_version(Cs)) ->
			(	Hv == none -> mismatch("Missing MCP-Protocol-Version header", [])
			;	Bv \== string(Hv) -> mismatch("MCP-Protocol-Version header doesn't match the body", [])
			;	modern_headers(S, Request, Ps, Params)
			)
		;	modern_version(Hv) ->
			(	meta_version(Params, _, _) -> mismatch("MCP-Protocol-Version header doesn't match the body", [])
			;	throw(mcp_error(-32602, "Missing io.modelcontextprotocol/protocolVersion in _meta", none, 400))
			)
		;	true
		)
	;	modern_version(Hv), J = list(_) -> throw(mcp_error(-32600, "Invalid Request", none, 400))
	;	true
	).

modern_headers(S, Request, Ps, Params) :-
	memberchk(string("method")-string(Method), Ps),
	header_is(Request, mcp_method, "Mcp-Method", Method),
	(	Method == "tools/call" ->
		(Params = pairs(PPs), memberchk(string("name")-string(Name), PPs) -> true ; Name = none),
		header_is(Request, mcp_name, "Mcp-Name", Name),
		(memberchk(string("arguments")-Args, PPs) -> true ; Args = pairs([])),
		S = server(_, _, Listed, _),
		(	member(pairs(T), Listed), memberchk(string("name")-string(Name), T) ->
			memberchk(string("inputSchema")-Schema, T),
			forall(header_param(Schema, Path, H), param_header(Request, Args, Path, H))
		;	true
		)
	;	true
	).

% A parameter whose schema has "x-mcp-header": H, reached by properties alone, is mirrored in Mcp-Param-H when given.

header_param(pairs(Ps), [K|Ks], H) :-
	memberchk(string("properties")-pairs(Props), Ps),
	member(string(K)-pairs(Sub), Props),
	(	Ks = [], memberchk(string("x-mcp-header")-string(H), Sub)
	;	header_param(pairs(Sub), Ks, H)
	).

param_header(Request, Args, Path, H) :-
	(	path_value(Path, Args, V), param_chars(V, Want) ->
		maplist(lower_char, H, L0),
		maplist(dash_underscore, L0, L),
		append("mcp_param_", L, NCs),
		atom_chars(Name, NCs),
		append("Mcp-Param-", H, Label),
		header_is(Request, Name, Label, Want)
	;	true
	).

path_value([], V, V).
path_value([K|Ks], pairs(Ps), V) :- memberchk(string(K)-V0, Ps), path_value(Ks, V0, V).

param_chars(string(Cs), Cs).
param_chars(number(N), Cs) :- integer(N), number_chars(N, Cs).
param_chars(boolean(B), Cs) :- atom_chars(B, Cs).

dash_underscore(C0, C) :- (C0 == (-) -> C = '_' ; C = C0).

% Header Name must be there, of header characters, and match Want once decoded if it is =?base64?...?=.

header_is(Request, Name, Label, Want) :-
	(	header(Request, Name, Cs0) -> true
	;	mismatch("Missing ~s header", [Label])
	),
	(	maplist(header_char, Cs0) -> true
	;	mismatch("Invalid characters in ~s header", [Label])
	),
	(	decoded(Cs0, Cs), Cs == Want -> true
	;	mismatch("~s header doesn't match the body", [Label])
	).

header(Request, Name, Cs) :-
	member(F, Request),
	(F = header(Name, V) -> true ; functor(F, Name, 1), arg(1, F, V)),
	!,
	text_chars(V, Cs).

header_char(C) :- C == '\t' -> true ; char_code(C, X), X >= 0x20, X =< 0x7E.

decoded(Cs, Plain) :-
	(	append("=?base64?", Rest, Cs), append(B, "?=", Rest) ->
		maplist(base64_char, B),
		chars_base64(Plain, B, [])
	;	Plain = Cs
	).

base64_char(C) :- (C @>= 'A', C @=< 'Z' ; C @>= 'a', C @=< 'z' ; digit(C) ; memberchk(C, "+/=")), !.

mismatch(Fmt, Args) :-
	format(chars(Msg), Fmt, Args),
	throw(mcp_error(-32020, Msg, none, 400)).

% An Authorization header with its scheme, which may be in any case, as "Bearer" if it is that one.

bearer(Cs, ['B', e, a, r, e, r, ' '|T]) :-
	Cs = [C1, C2, C3, C4, C5, C6, ' '|T],
	maplist(lower_char, [C1, C2, C3, C4, C5, C6], "bearer"),
	!.
bearer(Cs, Cs).

% Compares two texts in time that doesn't depend on where they differ.

same_chars(As, Bs) :-
	length(As, N),
	length(Bs, N),
	foldl(xor_char, As, Bs, 0, D),
	D =:= 0.

xor_char(X, Y, D0, D) :- char_code(X, A), char_code(Y, B), D is D0 \/ xor(A, B).

allowed_origin(O, Origins) :-
	(	memberchk(O, Origins) -> true
	;	member(Scheme, ["http://", "https://"]),
		member(Host, ["localhost", "127.0.0.1", "[::1]"]),
		append(Scheme, Host, Base),
		append(Base, Rest, O),
		(Rest == [] -> true ; Rest = [':'|Ds], Ds \== [], maplist(digit, Ds))
	->	true
	).

