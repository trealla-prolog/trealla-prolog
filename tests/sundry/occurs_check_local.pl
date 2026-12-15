% unify_with_occurs_check/2 and the occurs_check flag skipped the check when binding a variable the parser marked
% local, as never inside a compound in its clause. It could still be in one: as an operator's argument (X = g(Y)),
% or through another variable bound to it (arg/3), so the binding closed a cycle. Every binding is now checked.

:- use_module(library(lists)).
:- initialization(main).

mk(V, f(V)).
hd(X) :- X = g(Y), unify_with_occurs_check(X, Y).

items([]) --> [].
items([X|Xs]) --> [X], items(Xs).

op_eq :- X = g(Y), unify_with_occurs_check(X, Y).
op_eq_swapped :- X = g(Y), unify_with_occurs_check(Y, X).
op_eq_later :- X = g(Y), true, unify_with_occurs_check(X, Y).
op_eq_call :- X = g(Y), call(unify_with_occurs_check, X, Y).
op_twice :- X = f(Y, Y), unify_with_occurs_check(X, Y).
op_infix :- X = Y + 1, unify_with_occurs_check(X, Y).
op_conj :- X = (Y, a), unify_with_occurs_check(X, Y).
op_prefix :- X = -Y, unify_with_occurs_check(X, Y).
op_pair :- X = g(Y), unify_with_occurs_check(X-a, Y-a).
op_if :- ( X = g(Y), unify_with_occurs_check(X, Y) -> true ; fail ).
flag_true :- set_prolog_flag(occurs_check, true), X = g(Y), Y = X.
flag_call :- set_prolog_flag(occurs_check, true), X = g(Y), call(=(X), Y).
flag_error :- set_prolog_flag(occurs_check, error), X = g(Y), Y = X.
functor_arg :- functor(T, g, 1), arg(1, T, Y), unify_with_occurs_check(T, Y).
copy_arg :- copy_term(g(_), T), arg(1, T, Y), unify_with_occurs_check(T, Y).
nested :- X = g(g(Y)), unify_with_occurs_check(X, Y).
head_arg :- hd(_).
through_head :- mk(Y, T), unify_with_occurs_check(Y, T).
bind_first :- unify_with_occurs_check(X, Y), X = g(Y).
flag_false :- X = g(Y), call(=(X), Y).
dcg :- set_prolog_flag(occurs_check, true), length(L, 100), phrase(items(S), L), length(S, 100).

main :-
	Ns = [op_eq, op_eq_swapped, op_eq_later, op_eq_call, op_twice, op_infix, op_conj, op_prefix, op_pair, op_if,
		flag_true, flag_call, flag_error, functor_arg, copy_arg, nested, head_arg, through_head, bind_first,
		flag_false, dcg],
	forall(member(N, Ns), run(N)).

run(N) :-
	catch((call(N) -> R = yes ; R = no), error(E, _), functor(E, R, _)),
	set_prolog_flag(occurs_check, false),
	write(N-R), nl.
