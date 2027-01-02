% Goals with parts of them in variables, at random: call/1 and whatever else runs a goal replaces each by what it is bound to
% when called (ISO 7.6.2), so a ! in one cuts as if written there. Each goal has to do what it does written out, for which
% the rule's body is compiled with the variables in it and called with them bound. SWI-Prolog has a few wrong, in \+ of a
% clause, whose argument it compiles as part of the clause: to ISO \+ is a built-in that calls it, as in GNU Prolog.

:- use_module(library(lists)).
:- initialization(main).
:- dynamic([seed/1, trace/1, holed/3, written/2, count/2]).

rnd(N, R) :- retract(seed(S0)), S is (S0*1103515245+12345) mod 2147483648, assertz(seed(S)), R is (S >> 12) mod N.

note(X) :- ( var(X) -> assertz(trace(u)) ; assertz(trace(X)) ).

m(X) :- member(X, [1,2,3]).

r(1, X) :- m(X).
r(2, X) :- m(X), true.
r(3, X) :- call((r(2, X), ( X >= 2 -> ! ; true ))).

gen(0, Vs, G) :- !, rnd(12, K), rnd(3, N0), N is N0+1, rnd(3, I), nth0(I, Vs, V), leaf(K, N, V, G).
gen(D0, Vs, G) :- D is D0-1, rnd(20, K), node(K, D, Vs, G).

leaf(K, N, V, r(N, V)) :- K < 4, !.
leaf(4, _, V, note(V)).
leaf(5, N, V, ( var(V) -> true ; V =< N ; note(N) )).
leaf(6, N, V, (nonvar(V), V >= N)).
leaf(7, N, V, ( nonvar(V), V >= N -> ! ; true )).
leaf(8, _, _, fail).
leaf(9, _, _, throw(b)).
leaf(K, _, _, !) :- K >= 10.

node(K, D, Vs, (A, B)) :- K < 8, !, gen(D, Vs, A), gen(D, Vs, B).
node(K, D, Vs, ( A -> B ; C )) :- K < 10, !, gen(D, Vs, A), gen(D, Vs, B), gen(D, Vs, C).
node(10, D, Vs, ( A *-> B ; C )) :- gen(D, Vs, A), gen(D, Vs, B), gen(D, Vs, C).
node(11, D, Vs, (A ; B)) :- gen(D, Vs, A), gen(D, Vs, B).
node(12, D, Vs, \+ A) :- gen(D, Vs, A).
node(13, D, Vs, user:A) :- gen(D, Vs, A).
node(K, D, Vs, G) :- K >= 14, rnd(15, N), gen(D, Vs, A), gen(D, Vs, B), runs(N, A, B, G).

% What runs a goal: A, and for some B

runs(0, A, _, call(A)).
runs(1, A, _, once(A)).
runs(2, A, _, ignore(A)).
runs(3, A, _, \+ A).
runs(4, A, B, forall(A, B)).
runs(5, A, B, catch(A, _, B)).
runs(6, A, B, call(',', A, B)).
runs(7, A, B, call(','(A), B)).
runs(8, A, _, findall(x, A, _)).
runs(9, A, B, call((A, B))).
runs(10, A, B, catch((A, B), b, true)).
runs(11, A, B, call(( A ; B ))).
runs(12, A, B, call(user:(A, B))).
runs(13, A, B, once(( A -> B ; true ))).
runs(14, A, B, forall(true, (A, B))).

% Parts of a goal put in variables, with what each is to be bound to, which has variables in it too

hole(G, H, Bs0, Bs) :- rnd(3, 0), !, parts(G, H0, Bs0, Bs1), Bs = [H=H0|Bs1].
hole(G, H, Bs0, Bs) :- parts(G, H, Bs0, Bs).

parts(G, H, Bs0, Bs) :- goals(G, As, H, Hs), !, holes(As, Hs, Bs0, Bs).
parts(G, G, Bs, Bs).

holes([], [], Bs, Bs).
holes([A|As], [H|Hs], Bs0, Bs) :- hole(A, H, Bs0, Bs1), holes(As, Hs, Bs1, Bs).

goals((A, B), [A,B], (C, D), [C,D]).
goals(( A -> B ), [A,B], ( C -> D ), [C,D]).
goals(( A *-> B ), [A,B], ( C *-> D ), [C,D]).
goals(( A ; B ), [A,B], ( C ; D ), [C,D]).
goals(\+ A, [A], \+ B, [B]).
goals(M:A, [A], M:B, [B]).
goals(call(A), [A], call(B), [B]).
goals(once(A), [A], once(B), [B]).
goals(ignore(A), [A], ignore(B), [B]).
goals(forall(A, B), [A,B], forall(C, D), [C,D]).
goals(catch(A, E, B), [A,B], catch(C, E, D), [C,D]).
goals(findall(T, A, L), [A], findall(T, B, L), [B]).

trace_of(G, Vs, Trace) :-
	retractall(trace(_)),
	(	catch((G, notes(Vs), fail), E, note(E)) -> true ; true ),
	findall(X, trace(X), Trace).

notes([]).
notes([V|Vs]) :- note(V), notes(Vs).

bind([]).
bind([X=X|Bs]) :- bind(Bs).

round :-
	rnd(3, D0), D is D0+1, Vs = [_, _, _],
	rnd(15, N), gen(D, Vs, A), gen(D, Vs, B), runs(N, A, B, G),
	parts(G, H, [], Bs),
	retractall(holed(_, _, _)), retractall(written(_, _)),
	assertz((holed(Vs, Y, Bs) :- m(Y), H)),
	assertz((written(Vs, Y) :- m(Y), G)),
	copy_term(Vs, Vs1), trace_of((written(Vs1, Y1), note(Y1)), Vs1, T1),
	copy_term(Vs-Bs, Vs2-Bs2), bind(Bs2), copy_term(Vs-Bs, Vs3-Bs3),
	trace_of((bind(Bs2), Vs2 = Vs3, same_goals(Bs2, Bs3), holed(Vs3, Y3, Bs3), note(Y3)), Vs3, T2),
	(	T1 == T2 -> add(ok) ; add(wrong), ( count(wrong, 3) -> true ; true ), shown(H, Bs, T1, T2) ).

same_goals(Bs, Bs) :- bind(Bs).

shown(H, Bs, T1, T2) :- count(wrong, N), ( N =< 3 -> print(H), nl, print(Bs), nl, print(T1), nl, print(T2), nl, nl ; true ).

add(K) :- retract(count(K, N0)), N is N0+1, assertz(count(K, N)).

rounds(0) :- !.
rounds(N0) :- ( round -> true ; write(failed), nl ), N is N0-1, rounds(N).

main :- member(S, [1,2,3,4]), run(S, 1500), fail.
main.

run(S, N) :-
	retractall(seed(_)), assertz(seed(S)), retractall(count(_, _)), assertz(count(ok, 0)), assertz(count(wrong, 0)),
	rounds(N), count(wrong, W), write(S: wrong(W)), nl.
