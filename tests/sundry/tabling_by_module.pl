% Tables of predicates of one name in two modules are apart, as in SWI-Prolog: each had the other's answers. What names
% a table is looked up in the module calling, as a call is, so through its imports too, and M:Spec tables M's.

:- use_module(library(tabling)).
:- use_module(library(tables)).
:- use_module('tabling_modules/a', [both/1, un/1]).
:- use_module('tabling_modules/b').
:- initialization(main).

:- table of_user/1.
of_user(1).

% p/1 here is neither's

p(user).

:- table tm_c:k/1, tm_c:(l(_, sum), n/0).
tm_c:k(1).
tm_c:k(X) :- tm_c:k(Y), Y < 3, X is Y+1.
tm_c:l(a, 1).
tm_c:l(a, 2).
tm_c:n.

show(G) :- catch(findall(G, G, L0), error(E, _), L0 = [E]), msort(L0, L), numbervars(L, 0, _), writeq(L), nl.

calls(M) :- findall(M:V, current_table(M:V, _), L0), msort(L0, L), numbervars(L, 0, _), writeq(calls(L)), nl.

main :-
	show(tm_a:p(_)), show(tm_b:p(_)), show(p(_)), show(both(_)),
	show(tm_a:m(_,_)), show(tm_b:m(_,_)),
	show(tm_c:k(_)), show(tm_c:l(_,_)), show(tm_c:n),
	show(predicate_property(tm_c:k(_), tabled(_))), show(predicate_property(un(_), tabled)), show(predicate_property(p(_), tabled)),
	calls(tm_a), calls(tm_c), calls(user), calls(_),
	show(tnot(tm_a:p(2))), show(tnot(tm_a:p(4))), show(tnot(p(_))), show(tnot(tm_c:n)), show(notu(1)), show(notu(2)),
	show(ren(c)), show(notren(c)),
	show(delays(_,_)), show(call_delays(un(a), _)), show(call_residual_program(un(a), _)), show(answer_residual(un(a), _)),
	abolish_table(tm_a:p/1), abolish_table(un/1), calls(tm_a), calls(tm_b),
	abolish_table_subgoals(tm_b:m(b,_)), abolish_table_subgoals(tm_b:p(_)), calls(tm_b),
	show(abolish_table(p/1)), show(abolish_table(tm_c:nosuch/1)),
	abolish_module_tables(tm_c), calls(tm_c), calls(tm_b),
	forall(member(T, [(:- table 1:x/1), (:- table _:x/1), (:- table tm_c:x/a), (:- table (tm_c:x/1 as shared) as incremental)]), show(expand_term(T, _))).
