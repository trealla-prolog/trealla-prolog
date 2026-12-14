% Tools for tests/misc/mcp_stdio.sh and tests/misc/mcp_http.pl.

:- use_module(library(mcp)).
:- use_module(library(lists)).
:- use_module(library(actors)).

tools([
	tool(weather, "Weather in a city", '{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather),
	tool(temp, "A JSON result", '{"type":"object"}', temp),
	tool(noisy, "Writes to user_output, then answers", '{"type":"object"}', noisy),
	tool(boom, "Raises an error", '{"type":"object"}', boom),
	tool(nope, "Fails", '{"type":"object"}', nope),
	tool(echo, "Calls the actor echo", '{"type":"object"}', actor_call(echo))
]).

weather(pairs(Ps), Result) :-
	memberchk(string("city")-string(C), Ps),
	format(string(Result), "Sunny in ~s", [C]).

temp(_, pairs([string("celsius")-number(21)])).

noisy(_, "quiet") :-
	write(noise), nl,
	format(user_output, "more noise~n", []),
	thread_create((write(thread_noise), nl), T, []),
	thread_join(T, _).

boom(_, _) :- type_error(integer, x).
nope(_, _) :- fail.

echo :-
	actor_recv(M),
	(M = '$call'(From, Args) -> actor_reply(From, Args) ; true),
	echo.

serve_stdio :-
	tools(Ts),
	actor_spawn(echo, _, [name(echo), thread(true)]),
	mcp_serve(stdio, Ts, [name(test_server), version('1.0'), instructions("Ask about weather.")]).
