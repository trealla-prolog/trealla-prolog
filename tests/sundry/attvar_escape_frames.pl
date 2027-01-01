% An attributed variable made in a callee and bound into its caller's term kept the callee's frame from being freed,
% so a deterministic loop calling it kept a frame a call: bb_get/2 of a value with attributes did too. It moves out.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).

p(X) :- freeze(Y, true), X = f(Y).
self(X) :- freeze(Y, (write(woke(Y)), nl)), X = f(Y).
two(X) :- dif(Y, Z), X = h(Y, Z).
alias(X) :- freeze(Y, true), X = Y.

loop(_, 0) :- !.
loop(G, N) :- call(G, _), N1 is N-1, loop(G, N1).

bb(0) :- !.
bb(N) :- bb_get(k, f(X, _)), X = 1, N1 is N-1, bb(N1).

left(Name, G) :-
	statistics(frames, F0),
	call(G),
	statistics(frames, F),
	D is F - F0,
	( D < 100 -> R = ok ; R = left(D) ),
	write(Name-R), nl.

main :-
	left(escape, loop(p, 10000)),
	left(alias, loop(alias, 10000)),
	freeze(V, true), bb_put(k, f(V, _)),
	left(bb_get, bb(10000)),
	self(S), garbage_collect, S = f(A), A = 1,
	p(P), P = f(B), frozen(B, G), ( G = freeze:freeze(B1, user:true), B1 == B -> write(frozen_ok) ; write(G) ), nl,
	p(C), copy_term(C, f(D), Gs), ( Gs = [freeze:freeze(D1, user:true)], D1 == D -> write(copy_ok) ; write(Gs) ), nl,
	two(T), T = h(1, Z), ( Z = 1 -> write(dif_broken) ; write(dif_ok) ), nl,
	two(U), U = h(2, 3), write(U), nl.
