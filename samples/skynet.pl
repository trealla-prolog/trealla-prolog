% Skynet - https://github.com/atemerev/skynet
%
%     tpl samples/skynet.pl -g "run(1000000,10),halt"
%     tpl samples/skynet.pl -g "run(1000000,10,1),halt"      the whole tree on one thread
%
% A tree of a million actors: each spawns Div children over a slice of the range, sums what they report and reports the
% total to its parent, and a leaf reports its own ordinal. Size must be a power of Div.
%
% The actors are library(actors)', a thread actor per performance core with task actors under each. A Pid is a Pid
% whatever runs it, so a task reports to its parent the same way whether that is another task or the thread actor at
% the top of its share, and the thread actors report to the main thread the same way again. run/2 sizes the pool by
% the cpu_count_performance flag, as an even split that gives efficiency cores a share only waits for them (they are
% six times slower here); run/3 takes the count.
%
% The tree is split at the shallowest level with a subtree per thread, and the subtrees are dealt out evenly. Within a
% thread a node spawns and awaits one child at a time. A thread's tasks take turns from a FIFO queue, so spawning all
% Div at once grows the tree breadth first, which at this size held most of it alive at once and passed 7.3 GB of RSS.
% One at a time keeps O(depth) actors alive and costs nothing, since a thread's tasks share one core anyway: the
% parallelism comes from the threads. A thread actor's receive runs its tasks while it waits.
%
% Every actor reports exactly once, result/1 or failed/1, so a failure ends the run instead of leaving a parent
% waiting. Links would do it Erlang's way, at two more database facts per actor.
%
% At size=1000000 div=10 on an Apple M4 (4 performance and 6 efficiency cores), best of three: 4493 ms on four
% threads and 6222 ms on one. library(actors) asserts and retracts a fact for each actor, under a database lock the
% threads share; the same tree over library(actors/tasks), which kept none, took 2010 and 4110 ms.

:- use_module(library(lists)).
:- use_module(library(actors)).

skynet(Parent, Num, 1, _) :-
	!,
	actor_send(Parent, result(Num)).

skynet(Parent, Num, Size, Div) :-
	catch(spawn_and_sum(Num, Size, Div, Tot), E,
		( actor_send(Parent, failed(E)), throw(E) )),
	actor_send(Parent, result(Tot)).

spawn_and_sum(Num, Size, Div, Tot) :-
	NewSize is Size div Div,
	actor_self(Me),
	findall(X, (
		between(1, Div, Idx),
		NewNum is ((Idx - 1) * NewSize) + Num,
		actor_spawn(skynet(Me, NewNum, NewSize, Div), _),
		result(X)
	), Xs),
	sum_list(Xs, Tot).

result(X) :-
	actor_recv(Msg),
	(	Msg = result(X) -> true
	;	Msg = failed(E) -> throw(E)
	;	result(X)
	).

% A thread actor: the subtrees Lo..Hi-1 in turn, summed and reported once.

worker(Main, Lo, Hi, SubSize, Div) :-
	catch(slice(Lo, Hi, SubSize, Div, 0, Tot), E,
		( actor_send(Main, failed(E)), throw(E) )),
	actor_send(Main, result(Tot)).

slice(Idx, Hi, _, _, Tot, Tot) :-
	Idx >= Hi,
	!.

slice(Idx, Hi, SubSize, Div, Acc, Tot) :-
	Num is Idx * SubSize,
	actor_self(Me),
	actor_spawn(skynet(Me, Num, SubSize, Div), _),
	result(X),
	Acc1 is Acc + X,
	Idx1 is Idx + 1,
	slice(Idx1, Hi, SubSize, Div, Acc1, Tot).

% The shallowest level with at least one subtree per thread, or the leaves if the tree runs out first.

chunks(M0, _, _, Want, M0) :- M0 >= Want, !.
chunks(M0, Size, _, _, M0) :- M0 >= Size, !.
chunks(M0, Size, Div, Want, M) :-
	M1 is M0 * Div,
	chunks(M1, Size, Div, Want, M).

% Thread T of NT, from 1, gets subtrees Lo..Hi-1, the first M mod NT one extra.

share(M, NT, T, Lo, Hi) :-
	Base is M div NT,
	Extra is M mod NT,
	I is T - 1,
	Lo is (I * Base) + min(I, Extra),
	( I < Extra -> Cnt is Base + 1 ; Cnt = Base ),
	Hi is Lo + Cnt.

collect(0, Tot, result(Tot)) :- !.
collect(N, Acc, R) :-
	actor_recv(Msg),
	(	Msg = result(X)
	->	Acc1 is Acc + X, N1 is N - 1, collect(N1, Acc1, R)
	;	Msg = failed(E)
	->	R = failed(E)
	;	collect(N, Acc, R)
	).

% Reject a Size that is not a power of Div rather than hanging.

power_of(1, _) :- !.
power_of(Size, Div) :-
	Size > 1,
	0 =:= Size mod Div,
	Next is Size div Div,
	power_of(Next, Div).

run(Size, Div) :-
	(	current_prolog_flag(cpu_count_performance, NT) -> true ; NT = 4 ),
	run(Size, Div, NT).

run(Size, Div, Want) :-
	(	power_of(Size, Div)
	->	true
	;	format("size ~w is not a power of ~w~n", [Size,Div]), fail
	),
	chunks(1, Size, Div, Want, M),
	NT is min(Want, M),
	SubSize is Size div M,
	actor_self(Main),
	get_time(T0),
	forall(between(1, NT, T),
		(	share(M, NT, T, Lo, Hi),
			actor_spawn(worker(Main, Lo, Hi, SubSize, Div), _, [thread(true)])
		)),
	collect(NT, 0, Msg),
	get_time(T1),
	Ms is round((T1-T0)*1000),
	Expect is (Size * (Size - 1)) // 2,
	(	Msg = result(Tot)
	->	( Tot =:= Expect -> R = ok ; R = wrong(Tot,Expect) )
	;	Msg = failed(E) -> R = failed(E)
	;	R = unexpected(Msg)
	),
	format("size=~w div=~w threads=~w -> ~w in ~wms~n", [Size,Div,NT,R,Ms]).
