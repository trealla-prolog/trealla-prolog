% A goal's place in a clause is marked on its cells: followed by a cut (the next-cut flag) or ending the clause (the
% tail-call flag). The marks hold for that clause alone. A goal taken out as data by clause/2, clause/3 or
% retract/1 drops them, and a clause entering the database is marked afresh: one asserted from data kept the
% marks of wherever its goals came from. A goal marked as followed by a cut lost its alternatives. One marked as
% ending a clause, asserted to run before X = after, returned past it.

:- use_module(library(lists)).
:- initialization(main).

:- dynamic(p/0).
:- dynamic(pr/0).
:- dynamic(p5/0).
:- dynamic(p4/1).
:- dynamic(lp/1).
:- dynamic(a1/1).
:- dynamic(a2/1).
:- dynamic(a3/1).
:- dynamic(a4/1).
:- dynamic(a5/1).
:- dynamic(a6/1).

q(1). q(2). q(3).
rr(X) :- q(X).
rr(4).
p :- q(_), !, true.
pr :- rr(_), !.
p5 :- true, call(r(_)).
r(1).
goal(call(r(_))).
goal2(r(_)).
mid(G) :- G = call(r(_)), true.

n1(L) :- clause(p, (G, _)), findall(G, G, L).
n2(L) :- clause(p, (G, _), _), findall(G, G, L).
n3(L) :- clause(p, B), B = (G, _), findall(G, G, L).
n4(L) :- clause(pr, (G, _)), findall(G, G, L).
n5(L) :- clause(p, (G, _)), assertz((p4(X) :- G, X = 1)), findall(X, p4(X), L).
n6(L) :- clause(p, (G, _)), copy_term(G, G2), findall(G2, call(G2), L).
n7(L) :- clause(p, (G, _)), findall(G, (G, true), L).
n8(L) :- retract((p :- G, _)), findall(G, G, L), assertz((p :- q(_), !, true)).
n9(L) :- '$clause'(p, (G, _)), findall(G, G, L).

t1(Y) :- goal(G), assertz((a1(X) :- G, X = after)), a1(Y).
t2(Y) :- goal2(G), assertz((a2(X) :- G, X = after)), a2(Y).
t3(Y) :- term_to_atom(G, 'call(r(_))'), assertz((a3(X) :- G, X = after)), a3(Y).
t4(Y) :- clause(p5, (_, G)), assertz((a4(X) :- G, X = after)), a4(Y).
t5(Y) :- mid(G), assertz((a5(X) :- G, X = after)), a5(Y).
t6(Y) :- read_term_from_atom('(x :- a, call(r(_)))', (_ :- (_, G)), []), assertz((a6(X) :- G, X = after)), a6(Y).

% Asserted by a goal that doesn't end its clause, the loop still runs in a few frames: this runs first, as
% max_frames is the most the run has used.

lco :-
	assertz((lp(N) :- N > 0, N1 is N-1, lp(N1))), assertz(lp(0)), true,
	lp(100000),
	statistics(max_frames, F),
	( F < 1000 -> write(lco-ok) ; write(lco-F) ), nl.

main :-
	lco,
	forall(member(T, [n1,n2,n3,n4,n5,n6,n7,n8,n9,t1,t2,t3,t4,t5,t6]),
		( catch((call(T, R) -> true ; R = failed), E, R = caught(E)), write(T-R), nl )).
