% Random goals on an indexed predicate against the same clauses held in a list, as they are asserted and retracted.
% A goal is a clause with some of its subterms made variables, so its keys are partly bound in every way. The answers
% must be the ones =/2 gives, in database order. A failure prints its seed, goal and the two counts.

:- initialization(main).
:- dynamic(p/3).

% The high bits, as the low ones of such a generator soon repeat, and nb_setval/2, so that rnd(N, 0) failing uses its number up.

rnd(N, X) :- nb_getval(seed, S0), S is (S0*1103515245 + 12345) mod 2147483648, nb_setval(seed, S), X is (S >> 16) mod N.
pick(L, X) :- length(L, N), rnd(N, I), nth0(I, L, X).
picks(N, L, Xs) :- length(Xs, N), maplist(pick(L), Xs).

% A term with variables for its leaves.

shape(0, _) :- !.
shape(D, X) :- rnd(8, K), D1 is D-1, shape(K, D1, X).

shape(0, D, f(A)) :- !, shape(D, A).
shape(1, D, g(A)) :- !, shape(D, A).
shape(2, D, f(A, B)) :- !, shape(D, A), shape(D, B).
shape(3, D, A/B) :- !, shape(D, A), shape(D, B).
shape(4, D, [A]) :- !, shape(D, A).
shape(5, D, [A,B]) :- !, shape(D, A), shape(D, B).
shape(6, D, [A|B]) :- !, shape(D, A), shape(D, B).
shape(_, _, _).

leaves([a, b, c, 0, 1, 2, 1r3, 2r3, 1.0, 12345678901234567890, 12345678901234567891, "a", "ab", "abc", [], 'a b', 97, 98 | Cs]) :-
	findall(C, (member(A, [a, b, ab, abc]), atom_codes(A, C)), Cs).

% A seed's clauses use a few shapes and leaves, so that many share the start of a key.

key(X) :- b_getval(shapes, Ts), pick(Ts, T), copy_term(T, X), term_variables(X, Vs), b_getval(leaves, Ls), maplist(pick(Ls), Vs).

fact(p(A, B, N)) :- key(A), key(B), rnd(1000, N).

% Copy a term, making 1 subterm in N a new variable, and now and then one the variable W, which may come up again.

partial(N, _, _, _) :- rnd(N, 0), !.
partial(_, _, X, X) :- atomic(X), !.
partial(N, W, X, Y) :- X =.. [F|As], partial_args(As, N, W, Bs), Y =.. [F|Bs].

partial_args([], _, _, []).
partial_args([X|Xs], N, W, [Y|Ys]) :- ( rnd(25, 0) -> Y = W ; partial(N, W, X, Y) ), partial_args(Xs, N, W, Ys).

goal(Fs, p(A, B, C)) :-
	( rnd(8, 0) -> fact(F) ; pick(Fs, F) ), F = p(A0, B0, C0), pick([2,4,8,1000], N),
	rnd(4, K), ( K =:= 0 -> true ; partial(N, W, A0, A) ), ( K =:= 1 -> true ; partial(N, W, B0, B) ), ( rnd(4, 0) -> C = C0 ; true ).

check(S, G, Fs) :-
	findall(G, call(G), As), findall(G, member(G, Fs), Bs),
	(	As == Bs -> true
	;	length(As, N1), length(Bs, N2), format("seed ~w: ", [S]), print(G), format(" has ~w answers, not ~w~n", [N1, N2])
	).

step(K, _, Fs, [F|Fs]) :- K < 2, !, fact(F), asserta(F).
step(K, _, Fs, Gs) :- K < 6, !, fact(F), assertz(F), append(Fs, [F], Gs).
step(K, S, Fs, Gs) :- K < 9, !,
	goal(Fs, G), ( member(F, Fs), \+ F \= G -> Want = F ; Want = none ),
	copy_term(G, H), ( retract(H) -> Got = H ; Got = none ),
	( Got == Want -> true ; format("seed ~w: retract(", [S]), print(G), format(") was ~q, not ~q~n", [Got, Want]) ),
	( Want == none -> Gs = Fs ; once(select(Want, Fs, Gs)) ).
step(_, S, Fs, Fs) :- goal(Fs, G), check(S, G, Fs).

steps(0, _, _) :- !.
steps(N, S, Fs) :- rnd(30, K), step(K, S, Fs, Gs), !, N1 is N-1, steps(N1, S, Gs).
steps(_, S, _) :- format("seed ~w: a step failed~n", [S]).

facts(0, []) :- !.
facts(N, [F|Fs]) :- fact(F), assertz(F), N1 is N-1, facts(N1, Fs).

run(S) :-
	Seed is S*7919, nb_setval(seed, Seed),
	length(Ts, 3), maplist(shape(3), Ts), b_setval(shapes, Ts), leaves(L), picks(5, L, Ls), b_setval(leaves, Ls),
	retractall(p(_, _, _)), facts(150, Fs), ( S mod 2 =:= 0 -> both ; true ), steps(300, S, Fs).

% The index on two arguments together is built once 100 lookups have wanted it.

both :- forall(between(1, 150, _), (fact(p(A, B, _)), \+ p(A, B, none))).

main :- forall(between(1, 40, S), \+ \+ run(S)), write(done), nl.
