% The planner: schedules the building of a garden shed with clpz, for a crew of two, then has each task's notice
% drafted by a writer and checked by the checker, each on a node of its own. A notice the checker refuses goes back to
% a writer with the reason. A writer that crashes is restarted by its supervisor; one whose node goes leaves the
% writers group, and when none is left the planner starts one on a node that is still up, sending it the code.

:- module(planner, [start/4, run/1, run/2, schedule/3]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(clpz)).
:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(writer).

:- meta_predicate(run(?, 1)).

% task(Id, What, Key, Days, Crew, After): Key is what a notice must name, After the tasks that must end first.

task(materials, "buy the materials", material, 1, 1, []).
task(ground, "level the ground", ground, 2, 2, []).
task(floor, "lay the floor", floor, 2, 2, [ground, materials]).
task(frame, "raise the wall frames", frame, 3, 2, [floor]).
task(roof, "put on the roof", roof, 2, 2, [frame]).
task(door, "hang the door", door, 1, 1, [frame]).
task(paint, "paint the walls", paint, 2, 1, [roof]).
task(path, "lay a gravel path", path, 2, 1, [materials]).

% schedule(+Crew, -Plan, -Last): Plan lists Id-Start-End in the order of the start days, and Last is the earliest
% last day. Each last day is tried upwards from the least the constraints allow, so the first schedule is a shortest.

schedule(Crew, Plan, Last) :-
	findall(t(Id, _, D, C, As), task(Id, _, _, D, C, As), Ts),
	foldl(add_days, Ts, 0, Horizon),
	maplist(arg(2), Ts, Starts),
	Starts ins 1..Horizon,
	maplist(after(Ts), Ts),
	foldl(job, Ts, Jobs, 1, _),
	cumulative(Jobs, [limit(Crew)]),
	Last in 1..Horizon,
	maplist(ends_by(Last), Ts),
	fd_inf(Last, Low),
	between(Low, Horizon, Last),
	once(labeling([ff], Starts)),
	!,
	findall(S-(Id-S-E), (member(t(Id, S, D, _, _), Ts), E is S + D - 1), Ps),
	keysort(Ps, Sorted),
	pairs_values(Sorted, Plan).

after(Ts, t(_, S, _, _, As)) :-
	maplist(ends_before(Ts, S), As).

ends_before(Ts, S, A) :-
	memberchk(t(A, SA, DA, _, _), Ts),
	S #>= SA + DA.

job(t(_, S, D, C, _), task(S, D, E, C, I), I, I1) :-
	E #= S + D,
	I1 is I + 1.

ends_by(Last, t(_, S, D, _, _)) :-
	Last #>= S + D - 1.

add_days(t(_, _, D, _, _), H0, H) :- H is H0 + D.

% start(+Name, +Cookie, +Checker, +Writers): the planner as a node of its own, for nodes started by hand: it connects
% to the checker's node and the writers', then runs.

start(Name, Cookie, Checker, Writers) :-
	node_start([name(Name), cookie(Cookie)]),
	maplist(node_connect, [Checker|Writers]),
	run(Checker).

% run(+Checker[, :Hook]): plans, then has the notices drafted and checked, Checker the checker's node. Hook is called
% with the number of notices accepted so far after each.

run(Checker) :- run(Checker, nothing).

nothing(_).

run(Checker, Hook) :-
	schedule(2, Plan, Last),
	format("The plan, for a crew of two, ~d days:~n", [Last]),
	forall(member(Id-S-E, Plan), (task(Id, What, _, _, _, _), days(S, E, Days), format("  ~s~t~14|~w~t~26|~s~n", [Days, Id, What]))),
	format("~nThe notices, drafted by a writer and checked by the checker:~n"),
	foldl(notice(Checker, Hook), Plan, Notices, 0, _),
	format("~nThe notice board:~n"),
	forall(member(N, Notices), format("  ~s~n", [N])).

notice(Checker, Hook, Id-S-E, Text, N0, N) :-
	task(Id, What, Key, _, Crew, _),
	draft(job(Id, What, S, E, Crew), notice(S, E, Key), Checker, 1, none, Text),
	N is N0 + 1,
	call(Hook, N).

% A draft from a writer, checked, till one passes or ten tries have gone.

draft(Job, _, _, Try, _, "(no notice)") :-
	Try > 10,
	!,
	arg(1, Job, Id),
	say(Id, "no notice after ten tries", []).
draft(Job, Want, Checker, Try, Feedback, Text) :-
	arg(1, Job, Id),
	writer(Id, W),
	Try1 is Try + 1,
	catch(actor_call(W, draft(Job, Try, Feedback), Draft, 60), Error, true),
	(	var(Error)
	->	actor_call(checker@Checker, check(Draft, Want), Verdict),
		W = _@Node,
		(	Verdict == ok
		->	say(Id, "\"~s\" from ~w, accepted", [Draft, Node]),
			Text = Draft
		;	Verdict = rejected(Why),
			say(Id, "\"~s\" refused: ~s", [Draft, Why]),
			draft(Job, Want, Checker, Try1, Why, Text)
		)
	;	lost(Id, Error),
		sleep(0.2),
		draft(Job, Want, Checker, Try1, Feedback, Text)
	).

lost(Id, error(actor_error(_, noconnection), _)) :- !, say(Id, "the writer's node is down (noconnection)", []).
lost(Id, error(actor_error(_, exception(bad_output(_))), _)) :- !, say(Id, "the writer crashed on a draft that wasn't one line; its supervisor restarts it", []).
lost(Id, error(existence_error(actor, _), _)) :- !, say(Id, "the writer had gone", []).
lost(Id, error(timeout_error(_, _), _)) :- !, say(Id, "no draft in time", []).
lost(Id, E) :- say(Id, "the writer failed: ~q", [E]).

% A writer from the writers group. With none for a while, as when its node has gone, one is started on another node
% that is up, its code sent with the spawn.

writer(Id, W) :-
	(	member_within(20, W) -> true
	;	nodes([Node|_])
	->	say(Id, "no writer left: starting one on ~w, sending it the code", [Node]),
		actor_spawn(writer:writers, _, [node(Node), code(writer)]),
		member_within(50, W)
	;	throw(error(existence_error(writer, writers), run/2))
	).

member_within(N, W) :-
	(	pg_members(writers, [W-_|_]) -> true
	;	N > 0, sleep(0.1), N1 is N - 1, member_within(N1, W)
	).

days(D, D, Text) :- !, format(string(Text), "Day ~d", [D]).
days(S, E, Text) :- format(string(Text), "Days ~d-~d", [S, E]).

say(Id, Format, Args) :-
	format(string(Line), Format, Args),
	format("  ~w~t~13|~s~n", [Id, Line]).
