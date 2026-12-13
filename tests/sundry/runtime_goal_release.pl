% A goal named by a text atom made at run time, over 15 bytes so its text is counted, gives that count back once the
% name is interned: see `make leaks`. call/N, task_call/N and task_create/2 took one more on each call, and a goal
% run from a clause body, M:G, clause/2, retract/1 and assertz/1 interned a cell owning one without releasing it.

:- initialization(main).
:- dynamic(a_long_goal_name_for_release/0).

a_long_goal_name_for_release.
a_long_goal_name_for_release(_, _).

% Each goal is written in a clause body: meta-calling it, as check/2 does, takes another path.

body(call_1, N) :- call(N).
body(call_2, N) :- call(N, x, y).
body(once_call_2, N) :- once(call(N, x, y)).
body(qualified, N) :- user:N.
body(qualified_call, N) :- call(user:N).
body(findall, N) :- findall(x, N, [x]).
body(forall, N) :- forall(N, true).
body(not, N) :- \+ \+ N.
body(clause, N) :- clause(N, true).
body(retract, N) :- retract(N), assertz(a_long_goal_name_for_release).
body(assertz, N) :- assertz(N), retract(a_long_goal_name_for_release).
body(task_call, N) :- task_call(N).
body(task_call_2, N) :- task_call(N, x, y).
body(task_create, N) :- task_create(N, _), task_wait.

main :-
	atom_concat(a_long_goal_name, '_for_release', N),
	forall(
		member(Name, [call_1, call_2, once_call_2, qualified, qualified_call, findall, forall, not, clause, retract,
			assertz, task_call, task_call_2, task_create]),
		check(Name, body(Name, N))),
	forall(between(1, 100, _), (atom_concat(a_long_goal_name, '_for_release', M), body(call_1, M), body(call_2, M))),
	write(repeated), nl.

check(Name, Goal) :-
	(   catch(Goal, E, (format("~w threw ~q~n", [Name, E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).
