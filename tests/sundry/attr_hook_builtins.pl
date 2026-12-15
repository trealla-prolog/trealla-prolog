% A builtin that unified more than once dropped a hook flagged by any but its last unification, so memberchk/2,
% clause/2 and functor/3 could bind a frozen variable without waking its goal. memberchk/2 also committed to the
% first element that unified, before the hook could refuse it, and retractall/1 aborted on an attributed variable.
% memberchk/2 on an improper list gives a type error, as SWI does, whether or not a hook refused an element first.

:- use_module(library(freeze)).
:- use_module(library(dif)).
:- use_module(library(lists)).
:- initialization(main).

:- dynamic(f/1).
:- dynamic(d/1).

f(a).
f(b).

woke(X) :- write(woke(X)), write(' ').

t(memberchk_wakes) :- freeze(X, woke(X)), memberchk(X, [a]).
t(memberchk_skips) :- freeze(X, X == b), memberchk(X, [a,b,c]), write(X).
t(memberchk_none) :- freeze(X, X == z), \+ memberchk(X, [a,b,c]), write(none).
t(memberchk_elem) :- freeze(Y, Y == b), memberchk(c, [Y,c]), ( var(Y) -> write(unbound) ; write(Y) ).
t(memberchk_dif) :- dif(X, a), memberchk(X, [a,b,c]), write(X).
t(memberchk_det) :- call_cleanup((freeze(X, X \== a), memberchk(X, [a,b,c])), Det = true), write(X-Det).
t(memberchk_partial) :-
	freeze(X, X == b), memberchk(X, [a|T]), T = [Y|_],
	( var(X), X == Y -> write(extended) ; write(X-Y) ).
t(memberchk_tail_refuses) :- freeze(X, X == b), freeze(T, fail), ( memberchk(X, [a|T]) -> write(X-T) ; write(no) ).
t(memberchk_improper) :- catch(memberchk(c, [a|b]), error(E, _), true), write(E).
t(memberchk_hooked_improper) :- freeze(X, X == c), catch(memberchk(X, [a|b]), error(E, _), true), write(E).
t(clause_wakes) :- freeze(X, woke(X)), clause(f(X), true), !.
t(clause_skips) :- freeze(X, X == b), clause(f(X), true), write(X).
t(clause_all) :- findall(X, (freeze(X, X \== a), clause(f(X), true)), L), write(L).
t(functor_name) :- freeze(N, woke(N)), functor(g(a), N, _).
t(functor_arity) :- freeze(A, A == 2), \+ functor(g(a), _, A), write(refused).
t(functor_both) :- freeze(N, woke(N)), freeze(A, woke(A)), functor(g(a), N, A).
t(retractall_hooked) :-
	assertz(d(a)), assertz(d(b)),
	freeze(X, true), retractall(d(X)),
	findall(Z, d(Z), L), write(L).

main :-
	forall(
		member(Name, [memberchk_wakes, memberchk_skips, memberchk_none, memberchk_elem, memberchk_dif,
			memberchk_det, memberchk_partial, memberchk_tail_refuses, memberchk_improper, memberchk_hooked_improper,
			clause_wakes, clause_skips, clause_all, functor_name, functor_arity, functor_both, retractall_hooked]),
		( write(Name), write(': '), ( t(Name) -> true ; write(false) ), nl )).
