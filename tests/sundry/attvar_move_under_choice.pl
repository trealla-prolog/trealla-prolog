% An attributed variable met by a binding made under a choicepoint, as a clause's while its head is matched, did not
% move: frozen/2 and copy_term/3 kept frames a call through term_attvars_/3's head. It moves now, trailed so that
% backtracking puts it back with its attributes, and no hook takes the move for a binding.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).

loop(_, 0) :- !.
loop(G, N) :- call(G), N1 is N-1, loop(G, N1).

frozen_one :- freeze(X, true), frozen(X, G), G \== true, X = 1.
copy_one :- dif(X, a), copy_term(X, _, Gs), Gs \== [], X = b.

left(Name, G) :-
	statistics(frames, F0),
	call(G),
	statistics(frames, F),
	D is F - F0,
	( D < 100 -> R = ok ; R = left(D) ),
	write(Name-R), nl.

k(Y, f(Y)).
k(Y, g(Y)).

acc([], A, A).
acc([H|T], A0, A) :- acc(T, [H|A0], A).

main :-
	left(frozen, loop(frozen_one, 10000)),
	left(copy_term, loop(copy_one, 10000)),
	freeze(Y1, (write(woke(Y1)), nl)), ( k(Y1, X1), X1 = g(_) -> true ), Y1 = 1, write(X1), nl,
	dif(Y2, a), ( k(Y2, X2), X2 = g(_) -> true ), ( Y2 = a -> write(dif_broken) ; write(dif_ok) ), nl,
	freeze(Y3, (write(woke(Y3)), nl)), findall(X3, (k(Y3, X3), Y3 = 2), L3), write(L3), nl,
	( frozen(Y3, freeze:freeze(Z3, _)), Z3 == Y3 -> write(still_frozen) ; write(lost) ), nl,
	freeze(Y4, true), acc([Y4], [], X4), garbage_collect, X4 = [Z4],
	( frozen(Z4, freeze:freeze(W4, user:true)), W4 == Y4 -> write(acc_ok) ; write(acc_lost) ), nl.
