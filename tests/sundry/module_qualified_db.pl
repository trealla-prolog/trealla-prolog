% In a clause, m:retract(foo(X)) took user's foo/1 clause when user had a foo/1 too: a goal's arguments were bound to
% the predicates of the module being loaded, and only the goal right after M: was left for M. All of M:Goal is looked up
% in M now, as in SWI and Scryer, and each time a clause runs, as the next M can be another module.

:- initialization(main).
:- dynamic(t/2).

:- dynamic(foo/1).
:- dynamic(m1:foo/1).
:- dynamic(m1:head_as_text/0).

t(retract, X) :- m1:retract(foo(X)).
t(retract_rule, X) :- m1:retract((foo(X) :- true)).
t(retractall, X) :- m1:retractall(foo(_)), findall(Y, m1:foo(Y), X).
t(clause, X) :- m1:clause(foo(X), true).
t(clause_ref, X) :- m1:clause(foo(X), true, _).
t(call_n, X) :- m1:call(foo(X)).
t(conjunction, X) :- m1:(foo(X), true).
t(if_then_else, X) :- m1:(foo(X) -> true ; X = none).
t(negation, X) :- m1:(\+ foo(user)), X = yes.
t(findall, X) :- m1:findall(Y, foo(Y), X).
t(findall_retract, X) :- m1:findall(Y, retract(foo(Y)), X).
t(once, X) :- m1:once(retract(foo(X))).
t(catch, X) :- m1:catch(foo(X), _, true).
t(called, X) :- call(m1:retract(foo(X))).
t(inner_module, X) :- m1:m2:retract(foo(X)).
t(inner_head, X) :- m1:retract(m2:foo(X)).
t(module_at_run_time, X) :- M = m1, M:retract(foo(X)).
t(asserted, X) :- assertz((r(Y) :- m1:retract(foo(Y)))), r(X), retractall(r(_)).
t(after, X-Y) :- m1:retract(foo(X)), foo(Y).
t(before, X-Y) :- foo(X), m1:foo(Y).
t(text_head, X) :- atom_concat(head_as_, text, A), findall(B, retract((m1:A :- B)), X).
t(own_goal, X) :- user:retract(foo(X)).
t(each_retract, X) :- findall(Y, ( member(M, [m1,user,m2]), given(M, retract, Y) ), X).
t(each_clause, X) :- findall(Y, ( member(M, [m1,user,m2]), given(M, clause, Y) ), X).
t(each_called, X) :- findall(Y, ( member(M, [m1,user,m2]), given(M, called, Y) ), X).
t(each_in_once, X) :- findall(Y, ( member(M, [m1,user,m2]), given(M, in_once, Y) ), X).

given(M, How, X) :- lib:do(How, M, foo(X)).

lib:do(retract, M, H) :- M:retract(H).
lib:do(clause, M, H) :- M:clause(H, true).
lib:do(called, M, H) :- M:(H, true).
lib:do(in_once, M, H) :- M:once(H).

:- dynamic(r/1).

set :-
	retractall(foo(_)), retractall(m1:foo(_)), retractall(m2:foo(_)),
	assertz(foo(user)), assertz(m1:foo(m1)), assertz(m2:foo(m2)),
	retractall(m1:head_as_text), assertz(m1:head_as_text), assertz((m1:head_as_text :- fail)), assertz(m1:head_as_text).

main :-
	forall(
		clause(t(T, _), _),
		(	set,
			( catch(t(T, X), E, X = E) -> true ; X = failed ),
			findall(Y, foo(Y), L), findall(Y, m1:foo(Y), L1), findall(Y, m2:foo(Y), L2),
			format("~w: ~q, left ~q~n", [T, X, [L,L1,L2]])
		)
	).
