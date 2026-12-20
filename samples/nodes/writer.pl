% A writer's node: an actor registered as writer, which drafts the notice for a task, under a supervisor that starts
% it again when it crashes. It drafts with a language model through library(llm) if LLM_BASE_URL names an
% OpenAI-style server (llama-server's, Ollama's or a hosted one), LLM_MODEL naming the model if the server needs it,
% and otherwise offline, with a drafter in Prolog that makes the mistakes a model makes. Either way a draft that isn't
% one line of text crashes the writer, as Erlang would have it: the supervisor restarts it, and the planner asks again.

:- module(writer, [start/2, writers/0]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(llm)).
:- use_module(library(random)).
:- use_module(library(lists)).
:- node_code(writer).

start(Name, Cookie) :-
	node_start([name(Name), cookie(Cookie)]),
	actor_spawn(writers, _, [thread(true)]),
	forever.

forever :- actor_recv(_), forever.

% The supervisor, which the planner also spawns on another node when no writer is left, sending this file's code.

writers :-
	supervisor([child(writer:serve, [name(writer), thread(true)])], [max_restarts(20), period(10)]).

serve :-
	actor_self(Me),
	pg_join(writers, Me),
	serving.

serving :-
	actor_recv(Msg),
	(	Msg = '$call'(From, draft(Job, Try, Feedback)) -> draft(Job, Try, Feedback, Text), actor_reply(From, Text)
	;	true
	),
	serving.

% draft(+job(Id, What, Start, End, Crew), +Try, +Feedback, -Text): Feedback is none, or why the last draft was refused.

draft(Job, Try, Feedback, Text) :-
	(	getenv('LLM_BASE_URL', _) -> model_draft(Job, Feedback, Reply)
	;	offline_draft(Job, Try, Feedback, Reply)
	),
	split_string(Reply, "", " \t\r\n", [Text]),
	(	Text \== "", \+ sub_string(Text, _, _, _, "\n") -> true
	;	throw(bad_output(Text))
	).

model_draft(job(_, What, S, E, Crew), Feedback, Reply) :-
	days(S, E, Days),
	crew(Crew, _, People),
	format(string(Ask), "Task: ~s. Crew: ~s. The notice must start \"~s:\".", [What, People, Days]),
	(	Feedback == none -> User = Ask
	;	format(string(User), "~s Your last notice was refused: ~s. Write it again.", [Ask, Feedback])
	),
	findall(model(M), getenv('LLM_MODEL', M), Model),
	llm_chat([system-"You write notices for a building crew. Reply with the notice alone: one sentence of at most 14 words after the days, ending with a full stop.",
			user-User], Reply, [temperature(0.7), max_tokens(60)|Model]).

% Offline, a draft is picked at random, seeded by the task and the try, so a run repeats: right most of the time,
% wrong now and then in the ways a small model is, and less often once told what was wrong. It takes a moment, as a
% model would.

offline_draft(job(Id, What, S, E, Crew), Try, Feedback, Text) :-
	sleep(0.3),
	term_hash(Id-Try, H),
	Seed is abs(H) mod 1000003,
	set_random(seed(Seed)),
	( Feedback == none -> random_between(1, 100, R) ; random_between(13, 90, R) ),
	crew(Crew, You, People),
	days(S, E, Days),
	(	R =< 12 -> S1 is S + 1, E1 is E + 1, days(S1, E1, Wrong), format(string(Text), "~s: ~s will ~s.", [Wrong, You, What])
	;	R =< 20 -> format(string(Text), "~s: ~s will ~s, and should check every measurement twice before anything is fixed for good.", [Days, You, What])
	;	R =< 26 -> format(string(Text), "~s will ~s on ~s.", [You, What, Days])
	;	R =< 52 -> format(string(Text), "~s: ~s will ~s.", [Days, You, What])
	;	R =< 71 -> format(string(Text), "~s: ~s, ~s needed.", [Days, What, People])
	;	R =< 90 -> format(string(Text), "~s: ~s ~s, weather permitting.", [Days, You, What])
	;	format(string(Text), "Sure! Here is the notice:~n~n~s: ~s will ~s.", [Days, You, What])
	).

days(D, D, Text) :- !, format(string(Text), "Day ~d", [D]).
days(S, E, Text) :- format(string(Text), "Days ~d-~d", [S, E]).

crew(1, "one of you", "one person").
crew(2, "two of you", "two people").
crew(3, "three of you", "three people").
