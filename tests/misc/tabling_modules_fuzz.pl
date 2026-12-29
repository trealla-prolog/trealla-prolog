% Random programs with negation, over two modules with tabled predicates of the same names, against their well-founded
% model made by an alternating fixpoint. Each is written to the same two files, so it is loaded over the last one, whose
% tables and clauses must have gone. A failure prints its seed, the predicate, what it gave and what it should have.

:- use_module(library(tabling)).
:- use_module(library(lists)).
:- initialization(main).

rnd(N, X) :- b_getval(seed, S0), S is (S0*1103515245 + 12345) mod 2147483648, b_setval(seed, S), X is (S >> 8) mod N.
pick(L, X) :- length(L, N), rnd(N, I), nth0(I, L, X).
chance(N, M) :- rnd(M, X), X < N.

name(p). name(q). name(r).
module(tmf_a). module(tmf_b).
const(0). const(1). const(2). const(3).

% A rule is (M:H)-Body, Body fact(C) or a list of lit(Sign, M:N, self or edge(E)): of X itself, or of the Y in e(X, Y).

rules(Rs) :- findall(M:N, ( module(M), name(N) ), Hs), rules(Hs, Rs).

rules([], []).
rules([H|Hs], Rs) :- rnd(3, K0), K is K0+1, rules(K, H, Rs1), rules(Hs, Rs2), append(Rs1, Rs2, Rs).

rules(0, _, []) :- !.
rules(K, H, [H-B|Rs]) :- body(H, B), K1 is K-1, rules(K1, H, Rs).

body(_, fact(C)) :- chance(7, 20), !, rnd(4, C).
body(M:_, Ls) :- pick([1,1,2], K), lits(K, M, Ls).

lits(0, _, []) :- !.
lits(K, M, [lit(S, L, Arg)|Ls]) :-
	( chance(1, 3) -> S = neg ; S = pos ),
	( chance(1, 2) -> M1 = M ; pick([tmf_a,tmf_b], M1) ),
	pick([p,q,r], N), L = M1:N,
	( chance(1, 4) -> Arg = edge ; Arg = self ),
	K1 is K-1, lits(K1, M, Ls).

edges(M, [M-(A-B),M-(C-D),M-(E-F)]) :- rnd(4, A), rnd(4, B), rnd(4, C), rnd(4, D), rnd(4, E), rnd(4, F).

% As text

file(M, F) :- atomic_list_concat(['tmp_', M, '.pl'], F).

write_module(M, Rs, Es) :-
	file(M, F), open(F, write, S),
	format(S, ":- module(~q, []).~n:- use_module(library(tabling)).~n:- table p/1, q/1, r/1.~n", [M]),
	forall(const(C), format(S, "d(~w).~n", [C])),
	forall(member(M-(A-B), Es), format(S, "e(~w,~w).~n", [A,B])),
	forall(member((M:H)-B, Rs), ( clause_of(M, H, B, Cl), writeq(S, Cl), write(S, '.\n') )),
	close(S).

clause_of(_, H, fact(C), G) :- !, G =.. [H,C].
clause_of(M, H, Ls, (G :- d(X), B)) :- G =.. [H,X], goals(Ls, M, X, B).

goals([L], M, X, G) :- !, goal(L, M, X, G).
goals([L|Ls], M, X, (G,B)) :- goal(L, M, X, G), goals(Ls, M, X, B).

goal(lit(S, M1:N, Arg), M, X, G) :-
	( Arg == self -> Y = X, G = G2 ; G = (e(X,Y),G2) ),
	G0 =.. [N,Y],
	( M1 == M -> G1 = G0 ; G1 = M1:G0 ),
	( S == neg -> G2 = tnot(G1) ; G2 = G1 ).

% As ground rules, and their model

ground(Rs, Es, Gs) :-
	findall(a(M,H,C)-B, ( member((M:H)-B0, Rs), ( B0 = fact(C) -> B = [] ; const(C), ground_body(B0, M, C, Es, B) ) ), Gs).

ground_body([], _, _, _, []).
ground_body([lit(S, M1:N, Arg)|Ls], M, C, Es, [S-a(M1,N,D)|B]) :-
	( Arg == self -> D = C ; member(M-(C-D), Es) ),
	ground_body(Ls, M, C, Es, B).

% The least model with a negation true if its atom isn't in Assumed

least(Gs, Assumed, Model0, Model) :-
	findall(H, ( member(H-B, Gs), \+ memberchk(H, Model0), forall(member(S-A, B), holds(S, A, Assumed, Model0)) ), New),
	( New == [] -> Model = Model0 ; append(New, Model0, Model1), sort(Model1, Model2), least(Gs, Assumed, Model2, Model) ).

holds(pos, A, _, Model) :- memberchk(A, Model).
holds(neg, A, Assumed, _) :- \+ memberchk(A, Assumed).

well_founded(Gs, True0, True, Possible) :-
	least(Gs, True0, [], Possible0),
	least(Gs, Possible0, [], True1),
	( True1 == True0 -> True = True0, Possible = Possible0 ; well_founded(Gs, True1, True, Possible) ).

expected(M, H, True, Possible, L) :-
	findall(C-V, ( const(C), memberchk(a(M,H,C), Possible), ( memberchk(a(M,H,C), True) -> V = true ; V = undefined ) ), L).

given(M, H, L) :-
	G =.. [H,X],
	findall(X-V, ( call_delays(M:G, D), ( D == true -> V = true ; V = undefined ) ), L0),
	sort(L0, L).

check(Seed) :-
	b_setval(seed, Seed),
	rules(Rs), edges(tmf_a, E1), edges(tmf_b, E2), append(E1, E2, Es),
	forall(module(M), write_module(M, Rs, Es)),
	forall(module(M), ( file(M, F), consult(F) )),
	ground(Rs, Es, Gs), well_founded(Gs, [], True, Possible),
	findall(M:H, ( module(M), name(H) ), Hs0), ( chance(1, 2) -> Hs = Hs0 ; reverse(Hs0, Hs) ),
	forall(member(M:H, Hs),
		( expected(M, H, True, Possible, L), catch(given(M, H, L1), E, L1 = E),
		  ( L1 == L -> true ; writeq(failed(Seed, M:H, L1, L)), nl ) )).

main :-
	forall(between(1, 1500, Seed), check(Seed)),
	forall(module(M), ( file(M, F), delete_file(F) )),
	write(done), nl.
