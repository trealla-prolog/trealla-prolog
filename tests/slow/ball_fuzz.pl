% Random cyclic terms thrown and caught, against the terms themselves: each is a graph of 1 to 8 nodes, compounds and
% lists whose arguments are other nodes, shared variables and atomic terms, inside up to 3 more whose cells are those of
% calls still running, so told apart by frame alone. A ball must come back the same up to its variables, however it
% travels: caught at once, rethrown, past a catcher that doesn't match, through findall/3, a cleanup, an engine or a
% thread. Seeded, so the terms are the same each run and on SWI, where run/3 works too: a wrong one prints as Seed-Way,
% and check(Seed, Way) throws that one again.

:- initialization(main).
:- use_module(library(lists)).

terms(6000).

next(S0, S, N, R) :- S is (S0*1103515245 + 12345) mod 2147483648, R is (S >> 8) mod N.

nodes(0, []) :- !.
nodes(N, [_|Ns]) :- N1 is N-1, nodes(N1, Ns).

graph(Seed, T, Cyclic) :-
	S0 is Seed*7919 + 17,
	next(S0, S1, 8, K0), K is K0+1,
	nodes(K, Ns), Vs = [_,_,_],
	fill(Ns, Ns, K, Vs, S1, S2),
	next(S2, _, 4, W),
	Ns = [N1|_],
	(	W =:= 0 -> last(Ns, L), T = t(N1, L)
	;	W =:= 1 -> T = [x,N1|Ns]
	;	T = N1
	),
	(	acyclic_term(T) -> Cyclic = no ; Cyclic = yes ).

fill([], _, _, _, S, S).
fill([N|Ns], All, K, Vs, S0, S) :-
	next(S0, S1, 6, Kind),
	kind(Kind, N, All, K, Vs, S1, S2),
	fill(Ns, All, K, Vs, S2, S).

kind(0, f(A), All, K, Vs, S0, S) :- arg_(A, All, K, Vs, S0, S).
kind(1, g(A,B), All, K, Vs, S0, S) :- arg_(A, All, K, Vs, S0, S1), arg_(B, All, K, Vs, S1, S).
kind(2, [A|B], All, K, Vs, S0, S) :- arg_(A, All, K, Vs, S0, S1), arg_(B, All, K, Vs, S1, S).
kind(3, [A,B|C], All, K, Vs, S0, S) :- arg_(A, All, K, Vs, S0, S1), arg_(B, All, K, Vs, S1, S2), arg_(C, All, K, Vs, S2, S).
kind(4, h(p(A,q),[B],C), All, K, Vs, S0, S) :- arg_(A, All, K, Vs, S0, S1), arg_(B, All, K, Vs, S1, S2), arg_(C, All, K, Vs, S2, S).
kind(5, [r(1,"two",[3])|A], All, K, Vs, S0, S) :- arg_(A, All, K, Vs, S0, S).

arg_(A, All, K, Vs, S0, S) :-
	next(S0, S1, 10, R),
	(	R < 7 -> next(S1, S, K, I), nth0(I, All, A)
	;	R =:= 7 -> next(S1, S, 3, I), nth0(I, Vs, A)
	;	R =:= 8 -> S = S1, A = []
	;	S = S1, A = 12345678901234567890123
	).

% with(+Seed, +Do): do(Do, T) with the seed's term, the calls that built its outside still running. In one of two the
% outside's own end is the whole, X.

with(Seed, Do) :-
	graph(Seed, T, _),
	S0 is Seed*31 + 5, next(S0, S1, 4, D), next(S1, S, 2, C),
	(	C =:= 0 -> live(D, S, T, Do) ; closed(D, S, r(X,T), X, Do) ).

live(0, _, T, Do) :- do(Do, T).
live(D, S0, T, Do) :- D > 0, next(S0, S, 2, K), D1 is D-1, outer(K, D1, S, T, Do), D > 0.

outer(0, D, S, T, Do) :- live(D, S, w(D,_,T), Do), D >= 0.
outer(1, D, S, T, Do) :- live(D, S, [V,V|T], Do), D >= 0.

closed(0, _, T, X, Do) :- X = T, do(Do, T).
closed(D, S0, T, X, Do) :- D > 0, next(S0, S, 2, K), D1 is D-1, outer(K, D1, S, T, X, Do), D > 0.

outer(0, D, S, T, X, Do) :- closed(D, S, w(D,_,T), X, Do), D >= 0.
outer(1, D, S, T, X, Do) :- closed(D, S, [V,V|T], X, Do), D >= 0.

do(throw, T) :- throw(ball(T)).
do(same(B), T) :- same(B, T).
do(ship(Way), T) :- ship(Way, T, B), same(B, T).

% The same but for its variables, there being some way to pair them up: term_variables/2 orders those of a cyclic term
% by how it was built, so not by position.

same(T, B) :-
	term_variables(T, Vs), term_variables(B, Ws),
	length(Vs, N), length(Ws, N),
	number(Vs, 1),
	permutation(Vs, Ws),
	T == B, B == T,
	!.

number([], _).
number([V|Vs], N) :- V = v(N), N1 is N+1, number(Vs, N1).

ship(caught, T, B) :- catch(throw(T), B, true).
ship(inside, T, B) :- catch(throw(e(T,x)), e(B,_), true).
ship(rethrown, T, B) :- catch(catch(catch(throw(T), B1, throw(B1)), B2, throw(B2)), B, true).
ship(passed, T, B) :- catch(catch(throw(e(T)), other(_), true), e(B), true).
ship(cleanup, T, B) :- catch(setup_call_cleanup(true, throw(T), true), B, true).
ship(findall, T, B) :- catch(findall(x, throw(T), _), B, true).
ship(engine, Seed, B) :- engine_create(x, with(Seed, throw), E), catch(engine_next(E, _), ball(B), true), catch(engine_destroy(E), _, true).
ship(thread, Seed, B) :- thread_create(with(Seed, throw), Id, []), thread_join(Id, exception(ball(B))).

check(Seed, Way) :- memberchk(Way, [engine,thread]), !, ship(Way, Seed, B), with(Seed, same(B)).
check(Seed, Way) :- with(Seed, ship(Way)).

run(From, To, Ways) :-
	findall(S-W, (between(From, To, S), member(W, Ways), \+ catch(check(S, W), _, fail)), Bad),
	(	Bad == [] -> write(same) ; write(Bad) ), nl,
	findall(S, (between(From, To, S), graph(S, _, yes)), Cs), length(Cs, N),
	(	N*2 > To-From -> write('cyclic: most') ; write(cyclic(N)) ), nl.

ways([caught,inside,rethrown,passed,cleanup,findall,engine|Ws]) :-
	(	current_prolog_flag(threads, true) -> Ws = [thread] ; Ws = [] ).

main :- terms(N), ways(Ws), run(1, N, Ws), halt.
