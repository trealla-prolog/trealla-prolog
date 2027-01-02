% How far a !/0 cuts, at random: conditions, call/1, catch/3, \+, forall/2, findall/3 and rules, nested in each other, whose
% goals leave choices that are gone back into once the construct has been left. Each round's trace goes into a sum, and the
% sums are SWI-Prolog's. A ! in call/1 and the like cut the caller's choices too, once a rule called there was retried.

:- use_module(library(lists)).
:- initialization(main).
:- dynamic([seed/1, trace/1, body/2, sum/1, cuts/1]).

rnd(N, R) :- retract(seed(S0)), S is (S0*1103515245+12345) mod 2147483648, assertz(seed(S)), R is (S >> 12) mod N.

note(X) :- ( var(X) -> assertz(trace(u)) ; assertz(trace(X)) ).

m(X) :- member(X, [1,2,3]).

r(1, X) :- m(X).
r(2, X) :- m(X), true.
r(3, X) :- r(2, X), X > 1, note(r3).
r(4, X) :- \+ \+ m(X), r(1, X), note(r4).
r(5, X) :- ( X = 1 ; r(2, X) ), true.
r(6, X) :- call((r(2, X), ( X >= 2 -> ! ; true ))).

p(1, G) :- G, note(p1).
p(2, G) :- ( G -> note(p2) ; note(p2_else) ).
p(3, G) :- \+ \+ G, note(p3).
p(4, G) :- ( G *-> note(p4) ; note(p4_else) ).
p(5, G) :- m(X), note(X), G.
p(6, G) :- catch(G, none, true), true.

gen(0, Vs, G) :- !, rnd(13, K), rnd(3, N0), N is N0+1, rnd(3, I), nth0(I, Vs, V), leaf(K, N, V, G).
gen(D0, Vs, G) :- D is D0-1, rnd(20, K), node(K, D, Vs, G).

leaf(K, N0, V, r(N, V)) :- K < 4, !, N is N0 + 3*(K mod 2).
leaf(4, _, V, note(V)).
leaf(5, N, V, V = N).
leaf(6, N, V, (nonvar(V), V >= N)).
leaf(7, N, V, ( var(V) -> true ; V =< N ; note(N) )).
leaf(8, _, _, fail).
leaf(9, N, V, ( nonvar(V), V >= N -> ! ; true )).
leaf(10, _, _, !).
leaf(11, _, _, throw(b)).
leaf(12, N, _, note(N)).

node(K, D, Vs, (A, B)) :- K < 7, !, gen(D, Vs, A), gen(D, Vs, B).
node(K, D, Vs, ( A -> B ; C )) :- K < 9, !, gen(D, Vs, A), gen(D, Vs, B), gen(D, Vs, C).
node(9, D, Vs, ( A *-> B ; C )) :- gen(D, Vs, A), gen(D, Vs, B), gen(D, Vs, C).
node(10, D, Vs, \+ A) :- gen(D, Vs, A).
node(11, D, Vs, forall(A, B)) :- gen(D, Vs, A), gen(D, Vs, B).
node(12, D, Vs, once(A)) :- gen(D, Vs, A).
node(K, D, Vs, call(A)) :- K < 15, !, gen(D, Vs, A).
node(15, D, Vs, (A ; B)) :- gen(D, Vs, A), gen(D, Vs, B).
node(16, D, Vs, p(N, A)) :- rnd(6, N0), N is N0+1, gen(D, Vs, A).
node(17, D, Vs, catch(A, E, B)) :- rnd(2, K), nth0(K, [b, none], E), gen(D, Vs, A), gen(D, Vs, B).
node(18, D, Vs, findall(x, A, _)) :- gen(D, Vs, A).
node(19, D, Vs, ignore(A)) :- gen(D, Vs, A).

trace_of(G, Vs, Trace) :-
	retractall(trace(_)),
	(	catch((G, notes(Vs), fail), E, note(E)) -> true ; true ),
	findall(X, trace(X), Trace).

notes([]).
notes([V|Vs]) :- note(V), notes(Vs).

% Each is run as a term and as the body of a clause whose callers have choices of their own

run(clause, Vs, Trace) :- trace_of((m(X), body(Vs, Y), note(X-Y)), Vs, Trace).
run(term, Vs, Trace) :- body(Vs, term(G)), trace_of(p(5, G), Vs, Trace).

round :-
	rnd(3, D0), D is D0+2, Vs = [_, _, _], gen(D, Vs, G),
	retractall(body(_, _)),
	assertz((body(Vs, Y) :- m(Y), G)), assertz(body(Vs, 9)),
	trace(clause, Vs),
	retractall(body(_, _)), assertz(body(Vs, term(G))),
	trace(term, Vs).

trace(How, Vs0) :- copy_term(Vs0, Vs), run(How, Vs, Trace), length(Trace, Len), ( Len > 2000 -> true ; add(Trace) ).

add(Trace) :- member(X, Trace), code(X, C), retract(sum(S0)), S is (S0*31+C) mod 1000000007, assertz(sum(S)), fail.
add(_) :- retract(sum(S0)), S is (S0*31+7) mod 1000000007, assertz(sum(S)).

code(X-Y, C) :- !, code(X, A), code(Y, B), C is A*100+B.
code(X, C) :- integer(X), !, C = X.
code(X, C) :- atom_codes(X, L), codes(L, 11, C).

codes([], C, C).
codes([D|L], C0, C) :- C1 is (C0*7+D) mod 9973, codes(L, C1, C).

main :-
	assertz(seed(20270102)), assertz(sum(0)),
	forall(between(1, 30, B), ( forall(between(1, 200, _), round), sum(S), write(B-S), nl )).
