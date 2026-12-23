% Random goals against random clause heads, matched as heads and by one =/2 of whole terms. unify_head() has its own
% ways to bind a head's variables, so both must give the same answers, in the same order, with the same goals left on
% attributed variables. Every fourth seed runs with the occurs check on. A failure prints its seed, goal and clauses.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).
:- dynamic([goal/1, inner/5]).

rnd(N, X) :- b_getval(seed, S0), S is (S0*1103515245 + 12345) mod 2147483648, b_setval(seed, S), X is (S >> 8) mod N.
pick(L, X) :- length(L, N), rnd(N, I), nth0(I, L, X).

% Vs are the variables to use; a head's '_' is a new one.

term(Vs, D, X) :-
	rnd(20, R),
	(	R < 8 -> variable(Vs, X)
	;	( D =:= 0 ; R < 11 ) -> pick([a, b, 1, 2, "ab", [], 12345678901234567890, 1.5], X)
	;	D1 is D-1, term(Vs, D1, A), rnd(5, K), compound(K, A, Vs, D1, X)
	).

compound(0, A, _, _, X) :- !, X = g(A).
compound(K, A, Vs, D, X) :- term(Vs, D, B), pair(K, A, B, X).

pair(1, A, B, [A|B]) :- !.
pair(2, A, B, [A,B]) :- !.
pair(_, A, B, f(A, B)).

variable(head(Vs), X) :- !, ( rnd(4, 0) -> true ; pick(Vs, X) ).
variable(goal(Vs), X) :- pick(Vs, X).

terms(0, _, []) :- !.
terms(N, Vs, [X|Xs]) :- term(Vs, 2, X), N1 is N-1, terms(N1, Vs, Xs).

% One variable for most arguments, so that an argument meets what an earlier one bound.

shared(0, _, _, []) :- !.
shared(N, V, Vs, [X|Xs]) :- ( rnd(3, 0) -> term(Vs, 2, X) ; X = V ), N1 is N-1, shared(N1, V, Vs, Xs).

before(0, [A,B,C,_], A = f(B, C)).
before(1, [_,B,C,D], B = [C|D]).
before(2, [A,B,_,_], A = B).
before(3, [A,_,_,_], freeze(A, woken(A))).
before(4, [_,B,_,_], freeze(B, woken(f(B)))).
before(5, [A,B,_,_], dif(A, B)).
before(6, [A,_,C,D], (C = g(D), A = C)).
before(7, [_,_,C,D], (dif(C, a), freeze(D, woken(D)))).

woken(X) :- X \== b.

% What a body does with the head's variables: nothing, a last call, or calls that hand them on.

body(0, _, _, _, true).
body(1, X, Y, Z, same_as(r(X, Y, Z), _)).
body(2, X, Y, _, (same_as(X, Q), same_as(Q, Y))).

same_as(X, X).

clauses(0, _, []) :- !.
clauses(C, N, [cl(Hs, r(C, X, Y, Z), B)|Cs]) :-
	terms(N, head([X,Y,Z]), Hs), rnd(3, K), body(K, X, Y, Z, B), C1 is C-1, clauses(C1, N, Cs).

add([]).
add([cl(Hs, R, B)|Cs]) :- append(Hs, [R], As), H =.. [p|As], assertz((H :- B)), add(Cs).

by_unify(Gs, R, Cs) :- member(C, Cs), copy_term(C, cl(Hs, R0, B)), v(Gs, R) = v(Hs, R0), call(B).

answers(V, G, As) :- catch(findall(U-Us, (call(G), copy_term(V, U, Us)), As), E, As = [E]).

case(N, Vs, Before, Gs, Cs) :-
	rnd(4, N0), N is N0+1, length(Vs, 4),
	( rnd(5, R), R < 2 -> pick(Vs, V), shared(N, V, goal(Vs), Gs) ; terms(N, goal(Vs), Gs) ),
	rnd(14, K), ( before(K, Vs, Before) -> true ; Before = true ),
	rnd(3, C0), C is C0+1, clauses(C, N, Cs).

try(S) :-
	Seed is S*7919, b_setval(seed, Seed), case(N, Vs, Before, Gs, Cs),
	N1 is N+1, functor(P, p, N1), abolish(p/N1), dynamic(p/N1), add(Cs),
	append(Gs, [R], As), Goal =.. [p|As], V = Vs-R,
	caller(Vs, R, V, Before, Goal),
	( S mod 4 =:= 0 -> Occurs = true ; Occurs = false ), set_prolog_flag(occurs_check, Occurs),
	answers(V, goal(V), Xs), answers(V, (Before, by_unify(Gs, R, Cs)), Ys),
	set_prolog_flag(occurs_check, false),
	length(Xs, L), bb_get(answers, L0), L1 is L0+L, bb_put(answers, L1),
	( same(Xs, Ys) -> true ; write(differs(S)), nl, print((Before, Goal)), nl, print(Cs), nl, print(Xs), nl, print(Ys), nl ).

% The goal is made where its terms are, or half the time a call further on, where they are of an older frame.

caller(Vs, R, V, Before, Goal) :-
	retractall(goal(_)), retractall(inner(_, _, _, _, _)), rnd(2, K),
	(	K =:= 0 -> assertz((goal(V) :- Before, Goal))
	;	append(Vs, [R], As), Inner =.. [inner|As], assertz((Inner :- Goal)), assertz((goal(V) :- Before, Inner, true))
	).

% A variant, cyclic or not: they unify, with no variable of either bound or made another's.

same(X, Y) :-
	( cyclic_term(X) -> cyclic_term(Y) ; acyclic_term(Y) ),
	term_variables(X, Vs), term_variables(Y, Ws),
	\+ \+ ( X = Y, X == Y, distinct(Vs), distinct(Ws) ).

distinct(Vs) :- all_vars(Vs), sort(Vs, Ss), length(Vs, N), length(Ss, N).

all_vars([]).
all_vars([V|Vs]) :- var(V), all_vars(Vs).

main :-
	number_from('SEEDS', 100000, N), number_from('FROM', 1, F), bb_put(answers, 0),
	T is F+N-1, ( between(F, T, S), \+ try(S), write(failed(S)), nl, fail ; true ),
	bb_get(answers, L), write(done(N, L)), nl, halt.

number_from(V, D, N) :- ( getenv(V, A), atom_length(A, L), L > 0 -> ( atom(A) -> atom_number(A, N) ; number_chars(N, A) ) ; N = D ).
