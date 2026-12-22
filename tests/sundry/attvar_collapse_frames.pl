% A test before a cut, in a clause with later ones, and attributed variables about. The cut moves its frame down over
% the frames its call ended, but not with an attributed variable in it, nor past a frame holding one: a loop with one
% unbound at a turn's cut keeps a frame a turn till it returns, but each cut gives up at once rather than walk every
% frame kept, and one binding its variable before the cut keeps none. Every constraint still holds, as SWI has it.

:- use_module(library(lists)).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(when)).
:- use_module(library(atts)).
:- attribute foo/1.
:- dynamic(woke/1).

mark(V) :- assertz(woke(V)).

frames(Name, Most) :- statistics(frames, F), nb_getval(frames0, F0), ( F - F0 =< Most -> true ; write(Name-grew), nl ).
flat(Name) :- frames(Name, 100).
kept(Name) :- nb_getval(turns, N), frames(Name, N + 10).

% Made after the cut and passed down: the caller's frame holds it.

gf(0, X, X) :- !, kept(gf).
gf(N, X0, X) :- N > 0, !, freeze(V, mark(V)), N1 is N-1, gf(N1, [V|X0], X).
gf(_, _, _) :- fail.

gw(0, X, X) :- !, kept(gw).
gw(N, X0, X) :- N > 0, !, when(nonvar(V), mark(V)), N1 is N-1, gw(N1, [V|X0], X).
gw(_, _, _) :- fail.

% Made before the cut on the clause's own variable, then passed down unbound, or bound after the cut or before it.

gu(0, X, X) :- !, kept(gu).
gu(N, X0, X) :- N > 0, dif(V, N), !, N1 is N-1, gu(N1, [V-N|X0], X).
gu(_, _, _) :- fail.

gz(0, A, A) :- !, kept(gz).
gz(N, A, R) :- N > 0, dif(V, 1), !, V = 2, N1 is N-1, gz(N1, s(A), R).
gz(_, _, _) :- fail.

gzf(0, A, A) :- !, kept(gzf).
gzf(N, A, R) :- N > 0, freeze(V, mark(V)), !, V = N, N1 is N-1, gzf(N1, s(A), R).
gzf(_, _, _) :- fail.

gb(0, A, A) :- !, flat(gb).
gb(N, A, R) :- N > 0, dif(V, 1), V = 2, !, N1 is N-1, gb(N1, s(A), R).
gb(_, _, _) :- fail.

% Made once, in one turn's frame, unbound at its cut: the later turns' cuts move their frames down to that one.

gs(0, F, F) :- !, flat(gs).
gs(N, F0, F) :- N > 0, ( N =:= 9990 -> freeze(W, mark(W)), F1 = W ; F1 = F0 ), !, N1 is N-1, gs(N1, F1, F).
gs(_, _, _) :- fail.

% Kept a turn, and an inner loop each turn, whose cuts move its frames down to the one holding it, not past it.

gi(0, X, X) :- !, kept(gi).
gi(N, X0, X) :- N > 0, !, freeze(V, mark(V)), gi_inner(3, V), N1 is N-1, gi(N1, [V|X0], X).
gi(_, _, _) :- fail.
gi_inner(0, V) :- !, ( var(V) -> true ; mark(early) ).
gi_inner(K, V) :- K > 0, !, K1 is K-1, gi_inner(K1, V).
gi_inner(_, _).

% One constraint on two of the clause's own variables, or two naming each other.

gd(0, X, X) :- !, kept(gd).
gd(N, X0, X) :- N > 0, dif(A, B), !, N1 is N-1, gd(N1, [A-B|X0], X).
gd(_, _, _) :- fail.

gp(0, X, X) :- !, kept(gp).
gp(N, X0, X) :- N > 0, !, when(ground(A-B), mark(A-B)), N1 is N-1, gp(N1, [A-B|X0], X).
gp(_, _, _) :- fail.

% Attributes naming a variable of a frame the cut drops: the frozen goal still sees that variable.

h(0, _) :- !.
h(N, P) :- freeze(W, mark(P)), !, P = N, W = 1, N1 is N-1, h(N1, _).
h(_, _).

q1(R) :- q2(_, R).
q2(F, R) :- freeze(Go, F = fired), !, Go = go, R = F.
q2(_, none).

j(N) :- var(R), k(N, R).
k(N, R) :- put_atts(_A, foo(_B)), !, freeze(W, mark(R)), c(N, W, R).
k(_, _) :- mark(k2).
c(N, W, R) :- N > 0, !, R = r(N), W = 1.
c(_, _, _).

kp(R) :- put_atts(A, foo(B)), B = b, cp(f(A), R).
cp(T, R) :- true, !, R = T.
cp(_, _).

show(f(A)) :- ( get_atts(A, foo(X)) -> mark(attr(X)) ; mark(noattr) ).

% A copy's attributes, duplicate_term/2's, on the heap of the clause that cuts, which a move would wind back.

dt(0) :- !.
dt(N) :- N > 0, freeze(X, mark(dt(N))), duplicate_term(X, Y), !, X = 0, Y = 1, N1 is N-1, dt(N1).
dt(_).

% The cut's copy meets an attributed variable below the frames it drops, whose attributes name its own frame.

o5(0) :- !, kept(o5).
o5(N) :- N > 0, i5(N), N1 is N-1, o5(N1).
i5(N) :- freeze(Z, foo5(W)), m5(Z), Z = N, W = 1.
m5(Z) :- q5(_, Z).
q5(D, Z) :- D = Z, !, true.
q5(_, _).
foo5(_).

make_pair(P) :- dif(A, B), check(A-B, P).
check(P0, P) :- P0 = X-Y, var(X), var(Y), !, P = P0.
check(_, none).

use(N) :- length(L, N), maplist(=(z), L), msort(L, _).

p(Name, G) :-
	statistics(frames, F0), nb_setval(frames0, F0),
	( catch(G, E, (write(Name-caught(E)), nl, fail)) -> true ; write(Name-failed), nl ).

woken(L) :- findall(X, retract(woke(X)), L).

main :-
	N = 10000,
	nb_setval(turns, N),
	p(gf, (gf(N, [], Fs), Fs = [A, B|_], A = a, B = b, woken(Wf), write(gf(Wf)), nl)),
	p(gw, (gw(N, [], Ws), Ws = [C|_], C = c, woken(Ww), write(gw(Ww)), nl)),
	p(gu, (gu(N, [], Us), Us = [U1-K1, U2-_|_], ( U1 = K1 -> write(gu_lost) ; write(gu_kept) ), nl, U2 = x, write(gu(U2)), nl)),
	p(gz, (gz(N, z, Z), Z = s(_), write(gz_ok), nl)),
	p(gzf, (gzf(3, z, _), woken(Wz), write(gzf(Wz)), nl, gzf(N, z, _), woken(Wz2), length(Wz2, Lz), write(gzf(Lz)), nl)),
	p(gb, (gb(N, z, B0), B0 = s(_), write(gb_ok), nl)),
	p(gs, (gs(N, none, S), S = s, woken(Ws1), write(gs(Ws1)), nl)),
	p(gi, (gi(N, [], Is), Is = [I1, I2|_], I1 = x, I2 = y, woken(Wi), write(gi(Wi)), nl)),
	p(gd, (gd(N, [], Ds), Ds = [P-Q, P2-Q2|_], ( P = Q -> write(gd_lost) ; write(gd_kept) ), nl, P2 = 1, ( Q2 = 1 -> write(gd_lost) ; write(gd_kept) ), nl)),
	p(gp, (gp(N, [], Gs), Gs = [G1-G2|_], G1 = 1, woken(Wp1), G2 = 2, woken(Wp2), write(gp(Wp1, Wp2)), nl)),
	p(h, (h(3, _), woken(Wh), write(h(Wh)), nl)),
	p(q1, (q1(R1), write(q1(R1)), nl)),
	p(j, (j(3), j(4), woken(Wj), write(j(Wj)), nl)),
	p(kp, (kp(R2), show(R2), kp(R3), use(50), show(R3), show(R2), woken(Wk), write(kp(Wk)), nl)),
	p(pair, (make_pair(Pr), use(50), Pr = X-Y, ( X = Y -> write(pair_lost) ; write(pair_kept) ), nl)),
	p(dt, (dt(3), woken(Wd), write(dt(Wd)), nl)),
	p(o5, (o5(3000), write(o5_ok), nl)),
	findall(R, (gu(2, [], [X1-_|_]), member(R, [1, 2, 3]), X1 = R), Rs), write(gu_answers(Rs)), nl.
:- initialization(main).
