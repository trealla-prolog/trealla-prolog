% Driver for tests/misc/mcp_http.sh: library(mcp)'s HTTP transport on port 3447 (loopback, an extra origin), 3448 (a
% token and path /rpc) and 3459 (max_spawned(1)), asked by http_client.

:- use_module(library(mcp)).
:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(lists)).
:- use_module(library(actors)).
:- consult(tools).

:- dynamic(up/1).
:- dynamic(held/1).
:- dynamic(released/1).

ready(Port) :- assertz(up(Port)).

wait_up(Port, N) :-
	(	up(Port) -> true
	;	N > 0 -> sleep(0.05), N1 is N - 1, wait_up(Port, N1)
	;	format("port ~w not up~n", [Port]), halt(1)
	).

url(3447, 'http://127.0.0.1:3447/mcp').
url(3448, 'http://127.0.0.1:3448/rpc').
url(3459, 'http://127.0.0.1:3459/mcp').

until(G, N) :- (call(G) -> true ; N > 0 -> sleep(0.05), N1 is N - 1, until(G, N1)).

% A tool that waits till its key is released, as a slow one would.

hold(pairs(Ps), "released") :-
	memberchk(string("key")-string(K), Ps),
	assertz(held(K)),
	until(released(K), 200).

% Calls hold on a thread of the test's own, back once the tool is waiting.

held_call(Port, Label, Key, T) :-
	format(chars(B), "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"hold\",\"arguments\":{\"key\":\"~s\"}}}", [Key]),
	thread_create(json(Port, Label, B, []), T, []),
	until(held(Key), 200).

% A tool whose region, and opts.dry, are mirrored in Mcp-Param- headers on modern requests.

region(pairs(Ps), Result) :-
	memberchk(string("region")-string(R), Ps),
	format(string(Result), "in ~s", [R]).

region_schema('{"type":"object","properties":{"region":{"type":"string","x-mcp-header":"Region"},"opts":{"type":"object","properties":{"dry":{"type":"boolean","x-mcp-header":"Dry-Run"}}}},"required":["region"]}').

% A 2026-07-28 request to port 3447: Method, Params (JSON text after its _meta) and the headers given besides.

modern(Label, Method, Params, Headers) :-
	format(chars(B), "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"~s\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}~s}}", [Method, Params]),
	json(3447, Label, B, Headers).

modern_headers(Method, ['MCP-Protocol-Version'='2026-07-28', 'Mcp-Method'=Method]).

json(Port, Label, Body, Headers) :-
	url(Port, U),
	findall(request_header(N=V), member(N=V, Headers), Hs),
	show(Label, U, [post(string('application/json', Body))|Hs]).

show(Label, U, Opts) :-
	catch(
		(	http_get(U, Reply, [status_code(C)|Opts]),
			format("~w: ~d ~s~n", [Label, C, Reply])
		),
		E,
		format("~w: ~q~n", [Label, E])).

main :-
	forall(
		member(G, [mcp_serve(_, [], []), mcp_serve(tcp, [], []), mcp_serve(stdio, [bad], []), mcp_serve(stdio, [], nope),
			mcp_serve(http(x), [], []), mcp_serve(http(1), [], [tokn("x")]), mcp_serve(http(1), [], [token]),
			mcp_serve(http(1), [], [name(a), _])]),
		(catch(G, error(E, _), true), format("error: ~q~n", [E]))),
	mcp_serve(stdio, [], [path('/rpc'), token("x")]),
	format("after stdio: ok~n"),
	tools(Ts0),
	region_schema(RS),
	append(Ts0, [tool(hold, "Waits till released", '{"type":"object"}', hold), tool(region, "Names a region", RS, region)], Ts),
	actor_spawn(echo, _, [name(echo), thread(true)]),
	thread_create(mcp_serve(http(3447), Ts, [origins(['https://App.Example']), version('2.0'), started(user:ready)]), T1, []),
	thread_create(mcp_serve(http(3448), Ts, [token("s3cret"), path('/rpc'), version('3.0'), started(ready)]), T2, []),
	thread_create(mcp_serve(http(3459), Ts, [max_spawned(1), started(ready)]), T3, []),
	wait_up(3447, 100),
	wait_up(3448, 100),
	wait_up(3459, 100),

	Init = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}",
	Ping = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}",
	json(3447, init, Init, []),
	json(3447, notification, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", []),
	json(3447, utf8, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"weather\",\"arguments\":{\"city\":\"Zürich\"}}}", []),
	json(3447, actor, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"n\":7}}}", []),
	json(3447, batch, "[{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"},{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\"}]", []),
	json(3447, parse_error, "{", []),
	url(3447, U1),
	show(get, U1, []),
	show(wrong_path, 'http://127.0.0.1:3447/other', [post(string('application/json', Ping))]),
	json(3447, evil_origin, Ping, ['Origin'='http://evil.example']),
	json(3447, local_origin, Ping, ['Origin'='http://localhost:6274']),
	json(3447, listed_origin, Ping, ['Origin'='https://app.example']),
	json(3447, origin_port, Ping, ['Origin'='http://localhost:']),
	json(3447, bad_version, Ping, ['MCP-Protocol-Version'='1999-01-01']),
	json(3447, good_version, Ping, ['MCP-Protocol-Version'='2025-06-18']),
	held_call(3447, held, "k1", TH1),
	json(3447, while_held, Ping, []),
	assertz(released("k1")),
	thread_join(TH1, _),
	held_call(3459, held_alone, "k2", TH2),
	json(3459, over_max_spawned, Ping, []),
	assertz(released("k2")),
	thread_join(TH2, _),

	modern_headers('server/discover', HD),
	modern(m_discover, "server/discover", "", HD),
	modern_headers('tools/call', HC),
	Weather = ",\"name\":\"weather\",\"arguments\":{\"city\":\"Zürich\"}",
	modern(m_call, "tools/call", Weather, ['Mcp-Name'=weather|HC]),
	modern(m_name_base64, "tools/call", Weather, ['Mcp-Name'='=?base64?d2VhdGhlcg==?='|HC]),
	modern(m_name_bad_base64, "tools/call", Weather, ['Mcp-Name'='=?base64?d2VhdGhlcg!?='|HC]),
	modern(m_name_mismatch, "tools/call", Weather, ['Mcp-Name'=rain|HC]),
	modern(m_no_name, "tools/call", Weather, HC),
	modern(m_no_method, "tools/call", Weather, ['MCP-Protocol-Version'='2026-07-28', 'Mcp-Name'=weather]),
	modern(m_method_mismatch, "tools/call", Weather, ['MCP-Protocol-Version'='2026-07-28', 'Mcp-Method'='tools/list', 'Mcp-Name'=weather]),
	modern(m_no_version, "server/discover", "", ['Mcp-Method'='server/discover']),
	modern(m_old_version, "server/discover", "", ['MCP-Protocol-Version'='2025-06-18', 'Mcp-Method'='server/discover']),
	modern(m_new_version, "server/discover", "", ['MCP-Protocol-Version'='2099-01-01', 'Mcp-Method'='server/discover']),
	json(3447, m_no_meta, Ping, ['MCP-Protocol-Version'='2026-07-28', 'Mcp-Method'=ping]),
	modern_headers(ping, HP),
	modern(m_unknown_method, "ping", "", HP),
	modern(m_param, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"us-west1\"}", ['Mcp-Name'=region, 'Mcp-Param-Region'='us-west1'|HC]),
	modern(m_param_missing, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"us-west1\"}", ['Mcp-Name'=region|HC]),
	modern(m_param_mismatch, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"us-west1\"}", ['Mcp-Name'=region, 'Mcp-Param-Region'=eu|HC]),
	modern(m_param_base64, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"Zürich\"}", ['Mcp-Name'=region, 'Mcp-Param-Region'='=?base64?WsO8cmljaA==?='|HC]),
	modern(m_param_raw_utf8, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"Zürich\"}", ['Mcp-Name'=region, 'Mcp-Param-Region'='Zürich'|HC]),
	modern(m_param_nested, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"eu\",\"opts\":{\"dry\":true}}", ['Mcp-Name'=region, 'mcp-param-region'=eu, 'Mcp-Param-Dry-Run'=true|HC]),
	modern(m_param_nested_missing, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"eu\",\"opts\":{\"dry\":true}}", ['Mcp-Name'=region, 'Mcp-Param-Region'=eu|HC]),
	modern(m_param_null, "tools/call", ",\"name\":\"region\",\"arguments\":{\"region\":\"eu\",\"opts\":{\"dry\":null}}", ['Mcp-Name'=region, 'Mcp-Param-Region'=eu|HC]),
	json(3447, m_batch, "[{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"}]", ['MCP-Protocol-Version'='2026-07-28', 'Mcp-Method'=ping]),
	json(3447, m_notification, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}", ['MCP-Protocol-Version'='2026-07-28']),
	json(3448, m_token, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}", ['Authorization'='Bearer s3cret', 'MCP-Protocol-Version'='2026-07-28', 'Mcp-Method'='tools/list']),

	json(3448, no_token, Ping, []),
	json(3448, wrong_token, Ping, ['Authorization'='Bearer nope']),
	json(3448, token, Ping, ['Authorization'='Bearer s3cret']),
	json(3448, scheme_any_case, Ping, ['Authorization'='bEARER s3cret']),
	json(3448, token_exact_case, Ping, ['Authorization'='Bearer S3CRET']),
	json(3448, token_bad_version, Ping, ['Authorization'='Bearer s3cret', 'MCP-Protocol-Version'='x']),

	http_stop_server(3447, []),
	catch(http_get(U1, _, [status_code(_)]), _, true),
	http_stop_server(3448, []),
	url(3448, U2),
	catch(http_get(U2, _, [status_code(_)]), _, true),
	http_stop_server(3459, []),
	url(3459, U3),
	catch(http_get(U3, _, [status_code(_)]), _, true),
	thread_join(T1, S1),
	thread_join(T2, S2),
	thread_join(T3, S3),
	format("stopped: ~w ~w ~w~n", [S1, S2, S3]).
