% Agents for tests/misc/a2a_http.sh, a2a_client.sh and a2a_rest.sh: one goal that does what the first word of its
% message says, and tools for a model.

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).

:- dynamic(released/1).
:- dynamic(cleaned/0).
:- dynamic(ask_ended/1).
:- dynamic(holding/1).
:- dynamic(answered/1).

agent(Parts) :-
	(member(text(T), Parts) -> true ; T = "data"),
	(append(Cmd, [' '|Arg], T) -> true ; Cmd = T, Arg = []),
	atom_chars(C, Cmd),
	run(C, Arg, Parts).

run(echo, Arg, _) :- a2a_reply(Arg).
run(ask, _, _) :-
	a2a_ask("Your name?", Reply),
	member(text(Name), Reply),
	format(string(S), "Hello, ~s", [Name]),
	a2a_reply(S).
run(askid, _, _) :-
	a2a_message_id(M0),
	a2a_ask("Again?", _),
	a2a_message_id(M1),
	format(string(S), "~s then ~s", [M0, M1]),
	a2a_reply(S).
run(crash, _, _) :- throw(boom).
run(fail, _, _) :- fail.
run(reject, _, _) :- a2a_reject("Not today").
run(artifacts, _, _) :-
	a2a_status("halfway"),
	a2a_artifact(report, "part 1", [description("A report")]),
	a2a_artifact(report, ", part 2", [append(true)]),
	a2a_artifact(numbers, [data(list([number(1), number(2)]))]),
	a2a_reply("done").
run(hold, Cs, _) :- atom_chars(Key, Cs), hold(Key), a2a_reply("released").
run(sleep, _, _) :- setup_call_cleanup(true, sleep(30), assertz(cleaned)).
run(raw, _, Parts) :-
	member(raw(Bs, Os), Parts),
	a2a_artifact(copy, [raw(Bs, Os)]),
	length(Bs, N),
	format(string(S), "~d bytes", [N]),
	a2a_reply(S).
run(ids, _, _) :-
	a2a_task(Id, Ctx),
	length(Id, N),
	length(Ctx, M),
	format(string(S), "ids of ~d and ~d", [N, M]),
	a2a_reply(S).
run(data, _, Parts) :-
	(member(data(J), Parts) ; member(data(J, _), Parts)),
	!,
	once(phrase(json_chars(J), Cs)),
	a2a_reply(Cs).
run(bad, _, _) :- a2a_reply(foo(bar)).
run(badopt, _, _) :- a2a_artifact(x, "y", [index(1)]).
run(stream, _, _) :-
	a2a_status("working on it"),
	a2a_artifact(out, "a"),
	a2a_artifact(out, "b", [append(true)]),
	a2a_artifact(out, "c", [append(true), last_chunk(true)]),
	a2a_reply("done").

run(chunks, Cs, _) :-
	number_chars(N, Cs),
	forall(between(1, N, I), (format(string(S), "~d ", [I]), (I =:= 1 -> Os = [] ; Os = [append(true)]), a2a_artifact(out, S, Os))),
	a2a_reply("done").

run(parts, _, [_|Ps]) :- a2a_artifact(copy, Ps), a2a_reply("copied").
run(files, _, _) :-
	a2a_artifact(files, [url("https://example.org/f", [media_type("text/html")]), raw("ab", [])]),
	a2a_reply("files").
run(askc, Cs, _) :- atom_chars(Key, Cs), setup_call_cleanup(true, a2a_ask("Sure?", _), assertz(ask_ended(Key))).
run(holdask, Cs, _) :-
	atom_chars(Key, Cs),
	assertz(holding(Key)),
	hold(Key),
	setup_call_cleanup(true, a2a_ask("Shall I?", _), assertz(ask_ended(Key))).

run(askhold, Cs, _) :-
	atom_chars(Key, Cs),
	a2a_ask("Which?", [text(A)|_]),
	assertz(answered(Key)),
	hold(Key),
	format(string(S), "got ~s", [A]),
	a2a_reply(S).

hold(Key) :- (released(Key) -> true ; sleep(0.02), hold(Key)).

weather(pairs(Ps), Result) :-
	memberchk(string("city")-string(C), Ps),
	format(string(Result), "Sunny in ~s", [C]).

tools([tool(weather, "Weather in a city",
	'{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather)]).
