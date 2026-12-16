% A test before a cut, in a clause with later ones: the cut that drops the clause's choice moves its frame down over
% the caller's, which its call ended, so a loop of these keeps its frames flat; answers are as SWI gives them. An
% attributed variable can't be copied out, so the freeze/2 loop keeps its frames
:- use_module(library(lists)).
:- use_module(library(dif)).
:- use_module(library(freeze)).
flat(Name) :- statistics(frames, F), nb_getval(frames0, F0), ( F - F0 < 100 -> true ; write(Name-grew), nl ).
g1(0, _) :- !, flat(g1).
g1(N, K) :- N > 0, !, N1 is N-1, g1(N1, K).
g1(_, _) :- fail.
g2(0, Acc, Acc) :- !, flat(g2).
g2(N, Acc, R) :- N > 0, !, N1 is N-1, g2(N1, [N|Acc], R).
g2(_, _, _) :- fail.
t3(X) :- X > 0.
g3(0) :- !, flat(g3).
g3(N) :- t3(N), !, N1 is N-1, g3(N1).
g3(_) :- fail.
g4(0, _) :- !, flat(g4).
g4(N, s(X)) :- N > 0, !, N1 is N-1, g4(N1, X).
g4(_, _) :- fail.
g5(0, L, L) :- !, flat(g5).
g5(N, L0, L) :- N > 0, findall(X, member(X, [a,b]), Xs), T =.. [f, N, _], !, N1 is N-1, g5b(N1, [T-Xs|L0], L).
g5(_, _, _) :- fail.
g5b(N, L0, L) :- g5(N, L0, L).
gb(0, L, L) :- !, flat(gb).
gb(N, [X|T], L) :- N > 0, !, X = N, N1 is N-1, gb(N1, T, L).
gb(_, _, _) :- fail.
gt(0, T, T) :- !, flat(gt).
gt(N, T0, T) :- N > 0, !, N1 is N-1, gt(N1, f(T0, _), T).
gt(_, _, _) :- fail.
gv(0, L, L) :- !, flat(gv).
gv(N, L0, L) :- N > 0, term_variables(f(A, B, A), Vs), !, N1 is N-1, gv(N1, [Vs-A-B|L0], L).
gv(_, _, _) :- fail.
gf(0, X, X) :- !.
gf(N, X0, X) :- N > 0, !, freeze(V, (V == stop -> true ; true)), N1 is N-1, gf(N1, [V|X0], X).
gf(_, _, _) :- fail.
gd(0, _) :- !, flat(gd).
gd(N, X) :- N > 0, dif(X, N), !, N1 is N-1, gd(N1, X).
gd(_, _) :- fail.
gc(0, A, A) :- !, flat(gc).
gc(N, A0, A) :- N > 0, member(Y, [x, y]), Y == y, !, N1 is N-1, gc(N1, [Y|A0], A).
gc(_, _, _) :- fail.
gm(0, X) :- !, flat(gm), member(X, [a,b,c]).
gm(N, X) :- N > 0, !, N1 is N-1, gm(N1, X).
gm(_, _) :- fail.
gx(0) :- !, flat(gx), throw(done).
gx(N) :- N > 0, !, N1 is N-1, gx(N1).
gx(_) :- fail.
% A fact left a choice, then its caller built on the heap, which the collapse over the fact's frame must keep
gq(0, A, R) :- !, R = A.
gq(N, A, R) :- N > 0, !, q(X), T =.. [f, N, X], N1 is N-1, gq(N1, [T|A], R).
gq(_, _, _) :- fail.
q(1).
q(2).
q(3).
% A constraint on the clause's own variable names its frame, which then stays
gz(0, A, R) :- R = A.
gz(N, A, R) :- N > 0, dif(X, 1), !, q(X), N1 is N-1, gz(N1, s(A), R).
gr(0, _) :- !, fail.
gr(N, X) :- N > 0, !, N1 is N-1, gr(N1, X).
gr(_, b).
asserted :-
	assertz((a1(0, _) :- !, flat(a1))),
	assertz((a1(N, K) :- N > 0, !, N1 is N-1, a1(N1, K))),
	assertz((a1(_, _) :- fail)),
	assertz((a2(0, Acc, Acc) :- !, flat(a2))),
	assertz((a2(N, Acc, R) :- N > 0, !, N1 is N-1, a2(N1, [N|Acc], R))),
	assertz((a2(_, _, _) :- fail)).
p(Name, G) :-
	statistics(frames, F0), nb_setval(frames0, F0),
	( catch(G, E, (write(Name-caught(E)), nl, fail)) -> true ; write(Name-failed), nl ).
main :-
	N = 20000, numlist(1, N, NL), reverse(NL, RL),
	p(g1, g1(N, _)),
	p(g2, (g2(N, [], R2), (R2 == NL -> true ; write(g2_bad), nl))),
	p(g3, g3(N)),
	p(g4, (g4(N, S), nonvar(S), g4(3, S3), S3 = s(s(s(V3))), var(V3), write(g4_ok), nl)),
	p(g5, (g5(N, [], L5), length(L5, Len5), L5 = [f(1, A5)-[a,b]|_], write(g5(Len5)), nl, var(A5))),
	p(gb, (gb(N, Lb, []), (Lb == RL -> true ; write(gb_bad), nl))),
	p(gt, (gt(N, a, Tt), term_variables(Tt, Vt), length(Vt, LVt), write(gt(LVt)), nl)),
	p(gv, (gv(N, [], Lv), Lv = [Vs-A-B|_], (Vs == [A,B], A \== B -> write(gv_ok) ; write(gv_bad)), nl)),
	p(gf, (gf(1000, [], F), F = [P, Q|_], frozen(P, G0), (G0 \== true -> write(gf_frozen) ; write(gf_lost)), nl,
		P = stop, Q = go)),
	p(gd, (gd(5, D), \+ D = 3, D = 7, write(gd(D)), nl)),
	p(gc, (gc(N, [], C), length(C, LC), write(gc(LC)), nl)),
	p(gm, (findall(X, gm(N, X), Xs), write(Xs), nl)),
	p(gx, catch(gx(N), Ball, (write(caught(Ball)), nl))),
	p(gr, (findall(X, gr(100, X), Rs), write(gr(Rs)), nl)),
	p(gq, (findall(R, gq(3, [], R), Qs), length(Qs, LQ), Qs = [Q1|_], last(Qs, Q2), write(gq(LQ, Q1, Q2)), nl)),
	p(gz, (findall(R, gz(3, [], R), Zs), write(Zs), nl)),
	p(again, (findall(L, (member(M, [2,3]), gb(M, L, [])), Ls), write(Ls), nl)),
	asserted,
	p(a1, a1(N, _)),
	p(a2, (a2(N, [], Ra), (Ra == NL -> true ; write(a2_bad), nl))),
	write(done), nl.
:- initialization(main).
