% library(llm)'s tools(Tools) option and llm_agent/4 against a scripted OpenAI-style server on port 3446: the
% tools field, tool calls read back, each call run in order and answered with its id, arguments checked against
% the schema, errors sent to the model, max_steps, messages(All), and the caller's module.

:- use_module(library(llm)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_client)).
:- use_module('llm_tools/remote').
:- initialization(main).

:- dynamic(script/1).
:- dynamic(request/1).
:- dynamic(log/1).

:- http_handler('/v1/chat/completions', chat, []).
:- http_handler('/v1/stop', stop, []).

port(3446).

% The server answers each request with the next scripted reply: text(T), or calls([c(Id, Name, Args)]) with Args
% JSON text, or obj(Term) for an object, and Id none for no id.

chat(R) :-
	http_read_data(R, Body, [to(chars)]),
	phrase(json_chars(J), Body),
	assertz(request(J)),
	(	retract(script(S)) -> true ; S = text("no script left") ),
	reply(S, Reply),
	phrase(json_chars(Reply), Js),
	format("Content-type: application/json~n~n~s", [Js]).

stop(_) :-
	port(P),
	http_stop_server(P, []),
	format("~nbye~n").

reply(text(T), J) :- message(pairs([string("role")-string("assistant"), string("content")-string(T)]), J).
reply(calls(Cs), J) :-
	maplist(call_json, Cs, Js),
	message(pairs([string("role")-string("assistant"), string("content")-null, string("tool_calls")-list(Js)]), J).

call_json(c(Id, Name, Args), pairs(Ps)) :-
	(	Args = obj(A) -> true ; A = string(Args) ),
	F = string("function")-pairs([string("name")-string(Name), string("arguments")-A]),
	(	Id == none -> Ps = [string("type")-string("function"), F]
	;	Ps = [string("id")-string(Id), string("type")-string("function"), F]
	).

message(M, pairs([string("choices")-list([pairs([string("index")-number(0), string("message")-M])])])).

% Tools

weather(pairs(Ps), Result) :-
	memberchk(string("city")-string(C), Ps),
	assertz(log(C)),
	(	C == "Paris" -> Result = "sunny" ; Result = "rain" ).

boom(_, _) :- type_error(integer, x).
nope(_, _) :- fail.
silent(_, _).
temp(_, pairs([string("t")-number(21)])).
halting(_, _) :- throw(stop_now).
bad_result(_, f(x)).
count(pairs(Ps), N) :- memberchk(string("xs")-list(Xs), Ps), length(Xs, N).

weather_tool(tool(weather, "Weather in a city",
	'{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather)).

tools(Ts) :-
	weather_tool(W),
	Ts = [W,
		tool(boom, "Raises", '{"type":"object"}', boom),
		tool(nope, "Fails", '{"type":"object"}', nope),
		tool(silent, "Gives nothing", '{"type":"object"}', silent),
		tool(temp, "JSON", '{"type":"object"}', temp),
		tool(halting, "Throws", '{"type":"object"}', halting),
		tool(bad_result, "Bad", '{"type":"object"}', bad_result),
		tool(count, "Counts", pairs([string("type")-string("object"), string("properties")-pairs([
			string("xs")-pairs([string("type")-string("array"), string("items")-pairs([string("type")-string("integer")])]),
			string("unit")-pairs([string("enum")-list([string("c"), string("f")])]),
			string("n")-pairs([string("type")-list([string("integer"), string("null")])])])]), count)].

opts([base_url(URL)|Os], Os) :-
	port(P),
	format(atom(URL), "http://127.0.0.1:~d/v1", [P]).

% Printing: text with ~s, JSON as its text

show(Label, T) :- format("~w: ", [Label]), show(T), nl.

show(T) :- '$string'(T), !, format("\"~s\"", [T]).
show(tool_calls(Cs)) :- !, write('tool_calls(['), show_list(Cs), write('])').
show(call(Id, N, A)) :- !, format("call(\"~s\", ~q, ", [Id, N]), json(A), write(')').
show(Role-C) :- !, show_role(Role), write(-), show(C).
show(T) :- json_term(T), !, json(T).
show(T) :- writeq(T).

show_role(tool(Id)) :- !, format("tool(\"~s\")", [Id]).
show_role(R) :- writeq(R).

show_list([]).
show_list([X]) :- !, show(X).
show_list([X|Xs]) :- show(X), write(', '), show_list(Xs).

json_term(pairs(_)).
json_term(list(_)).
json_term(string(_)).

json(J) :- phrase(json_chars(J), Cs), format("~s", [Cs]).

% Last request's messages, from the given index on

sent(From) :-
	findall(J, request(J), Js),
	last(Js, J),
	J = pairs(Ps),
	memberchk(string("messages")-list(Ms), Ps),
	length(Skip, From),
	append(Skip, Rest, Ms),
	forall(member(M, Rest), (write('  '), json(M), nl)).

run(Label, Script, Goal) :-
	retractall(script(_)),
	retractall(request(_)),
	forall(member(S, Script), assertz(script(S))),
	(	catch(Goal, E, (show(Label, raised(E)), fail)) -> true
	;	var(E) -> format("~w: failed~n", [Label])
	;	true
	).

main :-
	(	current_prolog_flag(threads, true) -> go
	;	format("threads needed~n")
	).

go :-
	port(P),
	thread_create(http_server(http_dispatch, [port(P)]), T, []),
	sleep(0.2),
	tests,
	opts(Os, []),
	memberchk(base_url(U), Os),
	atom_concat(U, '/stop', Stop),
	catch(http_get(Stop, _, []), _, true),
	thread_join(T, _).

tests :-
	tools(Tools),
	weather_tool(W),
	opts(Os, []),

	run(chat_tools, [calls([c("call_1", "weather", "{\"city\":\"Paris\"}")])],
		(	llm_chat([user-"Weather?"], R1, [tools([W])|Os]), show(chat_tools, R1),
			request(pairs(Ps)), memberchk(string("tools")-TJ, Ps), write('  tools sent: '), json(TJ), nl
		)),

	run(agent, [calls([c("call_1", "weather", "{\"city\":\"Paris\"}")]), text("Sunny in Paris.")],
		(	llm_agent([user-"Weather in Paris?"], Tools, R2, [messages(All)|Os]), show(agent, R2),
			sent(1), length(All, N2), format("  messages: ~d~n", [N2]), last(All, L2), show(last, L2)
		)),

	run(in_order, [calls([c("a", "weather", "{\"city\":\"Oslo\"}"), c("b", "weather", "{\"city\":\"Paris\"}")]), text("Done.")],
		(	retractall(log(_)), llm_agent([user-"Two"], Tools, R3, Os), show(in_order, R3),
			findall(C, log(C), Cs), format("  ran: ~s, ~s~n", Cs), sent(2)
		)),

	run(schema, [calls([c("s1", "weather", "{\"city\":3}"), c("s2", "weather", "{}"), c("s3", "weather", "[1]"),
			c("s4", "count", "{\"xs\":[1,3.0,2.5,\"a\"],\"unit\":\"k\",\"n\":null}"), c("s5", "count", "{\"n\":1.5}"),
			c("s6", "count", "{\"xs\":[1],\"unit\":\"c\",\"n\":2}")]), text("ok")],
		(	llm_agent([user-"Bad args"], Tools, _, Os), sent(2) )),

	run(errors, [calls([c("e1", "nosuch", "{}"), c("e2", "boom", "{}"), c("e3", "nope", "{}"), c("e4", "silent", "{}"),
			c("e5", "temp", "{}"), c("e6", "weather", "not json")]), text("ok")],
		(	llm_agent([user-"Errors"], Tools, _, Os), sent(2) )),

	run(object_args, [calls([c(none, "weather", obj(pairs([string("city")-string("Paris")]))), c(none, "temp", "")]), text("ok")],
		(	llm_agent([user-"Object"], Tools, _, Os), sent(1) )),

	run(max_steps, [calls([c("m1", "temp", "{}")]), calls([c("m2", "temp", "{}")]), calls([c("m3", "temp", "{}")])],
		(	catch(llm_agent([user-"Loop"], Tools, _, [max_steps(2)|Os]), error(E7, _), true), show(max_steps, E7),
			findall(x, request(_), Rs7), length(Rs7, N7), format("  requests: ~d~n", [N7])
		)),

	run(throw_passes, [calls([c("h1", "halting", "{}")])],
		(	catch(llm_agent([user-"Halt"], Tools, _, Os), E8, true), show(throw_passes, E8) )),

	run(bad_result, [calls([c("b1", "bad_result", "{}")])],
		(	catch(llm_agent([user-"Bad"], Tools, _, Os), error(E9, _), true), show(bad_result, E9) )),

	run(module_goal, [calls([c("w1", "where", "{}")]), text("there")],
		(	ask_remote(qualified, R10), show(module_goal, R10), sent(2) )),

	run(module_tools, [calls([c("w2", "where", "{}")]), text("there")],
		(	ask_remote(list, R10b), show(module_tools, R10b), sent(2) )),

	run(qualified, [calls([c("q1", "w", "{\"city\":\"Paris\"}")]), text("ok")],
		(	llm_agent([user-"Q"], [tool(w, "W", '{"type":"object"}', user:weather)], _, Os), sent(2) )),

	run(history, [text("Cloudy.")],
		(	llm_chat([user-"Weather?", assistant-tool_calls([call("x1", weather, pairs([string("city")-string("Rome")]))]),
				tool("x1")-"rain"], R11, Os), show(history, R11), sent(1)
		)),

	run(response, [calls([c("r1", "temp", "{}")]), text("last")],
		(	llm_agent([user-"R"], Tools, _, [response(J12)|Os]), path(J12, Cs12), format("response: ~s~n", [Cs12]) )),

	forall(member(Label-G, [
			bad_tool-llm_agent([user-x], [foo], _, Os),
			bad_name-llm_agent([user-x], [tool("w", "d", '{}', g)], _, Os),
			bad_schema-llm_agent([user-x], [tool(w, "d", 'not json', g)], _, Os),
			bad_tools-llm_chat([user-x], _, [tools(nope)|Os]),
			bad_tool_id-llm_chat([tool(1)-x], _, Os),
			bad_call-llm_chat([assistant-tool_calls([x])], _, Os),
			bad_args-llm_chat([assistant-tool_calls([call("i", n, f(x))])], _, Os),
			bad_steps-llm_agent([user-x], [], _, [max_steps(a)|Os])
		]),
		(	catch((G, E = none), error(E, _), true) -> show(Label, E) ; format("~w: failed~n", [Label]) )).

path(pairs(Ps), Cs) :-
	memberchk(string("choices")-list([pairs(Ch)]), Ps),
	memberchk(string("message")-pairs(M), Ch),
	memberchk(string("content")-string(Cs), M).
