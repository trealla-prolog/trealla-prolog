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
% stdio, where the host starts tpl: a JSON-RPC message a line each way. stdout carries the protocol alone, so
% user_output is stderr while it serves, for every thread: what tools and actors write goes there.
%
% http(Port), the Streamable HTTP transport without streams: POST a message to path(Path), '/mcp' by default, and
% get its answer as JSON, or 202 for a notification; other methods get 405. It listens on 127.0.0.1 only, unless
% token(Token) is given, which every request must then present as Authorization: Bearer Token, and then on every
% address. A request with an Origin header is refused (403) unless it is a loopback one or listed in
% origins(Origins), against DNS rebinding, and one naming an MCP-Protocol-Version not answered here gets 400.
% ssl(SSL), timeout(Secs) and started(Goal) go to http_server/2, Goal run where the tools are.
%
% Other options: name(Name) and version(Version) for serverInfo, tpl and its version by default, and
% instructions(Text) for the host.

:- use_module(library(lists)).
:- use_module(library(json)).
:- use_module(library(llm)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_client)).

% The protocol versions answered, newest first: a client asking for another gets the newest.

protocol_version("2025-11-25").
protocol_version("2025-06-18").
protocol_version("2025-03-26").
protocol_version("2024-11-05").

mcp_serve(Transport, MTools, Options) :-
	Ctx = mcp_serve/3,
	must_be(list, Options),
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
% batch of them.

answer(S, Cs, Reply) :-
	(	catch(phrase(json_chars(J), Cs), _, fail) -> handle(S, J, Reply)
	;	Reply = error(null, -32700, "Parse error")
	).

handle(S, list(Ms), Reply) :-
	!,
	(	Ms == [] -> Reply = error(null, -32600, "Invalid Request")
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
		catch(request(Method, Params, S, Result), mcp_error(Code, Msg), true),
		(var(Code) -> Reply = result(Id, Result) ; Reply = error(Id, Code, Msg))
	;	Reply = none
	).
message(_, pairs(Ps), none) :-
	memberchk(string("id")-_, Ps),
	(memberchk(string("result")-_, Ps) ; memberchk(string("error")-_, Ps)),
	!.
message(_, _, error(null, -32600, "Invalid Request")).

request("initialize", Params, server(_, _, _, info(Name, Version, Instructions)), pairs(Fs)) :-
	!,
	(	Params = pairs(Ps), memberchk(string("protocolVersion")-string(Asked), Ps), protocol_version(Asked) -> V = Asked
	;	once(protocol_version(V))
	),
	(Instructions == none -> I = [] ; I = [string("instructions")-string(Instructions)]),
	append([string("protocolVersion")-string(V),
		string("capabilities")-pairs([string("tools")-pairs([string("listChanged")-boolean(false)])]),
		string("serverInfo")-pairs([string("name")-string(Name), string("version")-string(Version)])], I, Fs).
request("ping", _, _, pairs([])) :- !.
request("tools/list", _, server(_, _, Listed, _), pairs([string("tools")-list(Listed)])) :- !.
request("tools/call", Params, server(M, Tools, _, _), Result) :-
	!,
	(	Params = pairs(Ps), memberchk(string("name")-string(Ns), Ps) -> true
	;	throw(mcp_error(-32602, "Missing tool name"))
	),
	(memberchk(string("arguments")-Args, Ps) -> true ; Args = pairs([])),
	atom_chars(Name, Ns),
	llm:tool_run_(M, Tools, mcp_serve/3, Name, Args, Status, Content),
	(	Status == no_tool -> format(chars(Msg), "Unknown tool: ~s", [Ns]), throw(mcp_error(-32602, Msg))
	;	true
	),
	text_chars(Content, Cs),
	Text = list([pairs([string("type")-string("text"), string("text")-string(Cs)])]),
	(	Status = ok(R) ->
		(R = pairs(_) -> Structured = [string("structuredContent")-R] ; Structured = []),
		append([string("content")-Text|Structured], [string("isError")-boolean(false)], Fs)
	;	Fs = [string("content")-Text, string("isError")-boolean(true)]
	),
	Result = pairs(Fs).
request(_, _, _, _) :-
	throw(mcp_error(-32601, "Method not found")).

% A reply as a json_chars//1 term.

reply_json(result(Id, R), pairs([string("jsonrpc")-string("2.0"), string("id")-Id, string("result")-R])).
reply_json(error(Id, Code, Msg), pairs([string("jsonrpc")-string("2.0"), string("id")-Id,
		string("error")-pairs([string("code")-number(Code), string("message")-string(Msg)])])).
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
	(user:stream_property(Out, alias(user_output)) -> true ; Out = Cur),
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
	(	Want \== none, \+ (memberchk(authorization(A), Request), text_chars(A, Got), same_chars(Got, Want)) ->
		format("Status: 401 Unauthorized~nWWW-Authenticate: Bearer~nContent-type: text/plain~n~nunauthorized~n")
	;	memberchk(mcp_protocol_version(V), Request), \+ (text_chars(V, Vs), protocol_version(Vs)) ->
		format("Status: 400 Bad Request~nContent-type: text/plain~n~nunsupported MCP-Protocol-Version~n")
	;	memberchk(method(post), Request) ->
		http_read_data(Request, Body0, [to(chars)]),
		utf8_chars(Body0, Body),
		answer(S, Body, Reply),
		(	Reply == none -> format("Status: 202 Accepted~n~n")
		;	reply_text(Reply, Cs),
			format("Content-type: application/json~n~n~s", [Cs])
		)
	;	format("Status: 405 Method Not Allowed~nAllow: POST~nContent-type: text/plain~n~nPOST only~n")
	).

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

% A body read as bytes, decoded as UTF-8; one that isn't UTF-8 is kept as it came.

utf8_chars(Bytes, Cs) :-
	(	catch((maplist(char_code, Bytes, Codes), utf8_codes(Codes, Cs0)), _, fail) -> Cs = Cs0
	;	Cs = Bytes
	).

utf8_codes([], []).
utf8_codes([B|Bs], [C|Cs]) :-
	(	B < 0x80 -> Code = B, Rest = Bs
	;	B >= 0xC0, B < 0xE0 -> Bs = [B1|Rest], cont(B1), Code is ((B /\ 0x1F) << 6) \/ (B1 /\ 0x3F)
	;	B >= 0xE0, B < 0xF0 -> Bs = [B1, B2|Rest], cont(B1), cont(B2),
		Code is ((B /\ 0x0F) << 12) \/ ((B1 /\ 0x3F) << 6) \/ (B2 /\ 0x3F)
	;	B >= 0xF0, B < 0xF8 -> Bs = [B1, B2, B3|Rest], cont(B1), cont(B2), cont(B3),
		Code is ((B /\ 0x07) << 18) \/ ((B1 /\ 0x3F) << 12) \/ ((B2 /\ 0x3F) << 6) \/ (B3 /\ 0x3F)
	),
	char_code(C, Code),
	utf8_codes(Rest, Cs).

cont(B) :- B >= 0x80, B < 0xC0.
