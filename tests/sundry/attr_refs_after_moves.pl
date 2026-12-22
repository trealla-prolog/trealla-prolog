% Attributes name their variables by frame and slot, a value from get_atts/2 points into them, and binding or unifying
% attributed variables leaves global slots naming frames too. So a cut doesn't move a frame down over dead ones when it
% holds an attributed variable, nor move one over such a frame (collapse_cut_frame()). Each case here went wrong when
% the frame's own attributed variables moved with it, and each answer is SWI's.

:- use_module(library(lists)).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(when)).
:- use_module(library(atts)).
:- attribute foo/1.

verify_attributes(_, _, []).

same(A, B, Name) :- ( A == B -> write(Name-same) ; write(Name-different) ), nl.

% Two constrained variables unified before the cut stay one. Each case calls from a frame that ends in the call, so
% the cut finds that frame dead below its own.

t1 :- q1(R), write(t1(R)), nl.
q1(R) :- A = a, B = b, r1(R, A-B).
r1(R, _) :- dif(X, a), dif(Y, b), X = Y, !, ( X = b -> R = wrong(X, Y) ; R = ok ).
r1(none, _).

t2 :- q2(_), write(t2-done), nl.
q2(R) :- A = a, B = b, r2(R, A-B).
r2(R, _) :- freeze(X, true), freeze(Y, true), X = Y, !, ( X == Y -> write(t2-same) ; write(t2-different) ), nl, R = t(X, Y).
r2(none, _).

t3 :- q3(_), write(t3-done), nl.
q3(R) :- A = a, B = b, r3(R, A-B).
r3(R, _) :- when(nonvar(X), true), when(nonvar(Y), true), X = Y, !, ( X == Y -> write(t3-same) ; write(t3-different) ), nl, R = t(X, Y).
r3(none, _).

t4 :- q4, write(t4-done), nl.
q4 :- A = a, B = b, r4(A-B, g(Z), Z).
r4(_, P, _) :- freeze(X, true), freeze(K, (write(t4-woke), nl)), P = X, !, same(X, P, t4), K = 1.
r4(_, _, _).

% A value from get_atts/2, its variable met by the cut's copy through a term on the heap.

t5 :- q5(_), write(t5-done), nl.
q5(A) :- r5(A, a).
r5(_, _) :- put_atts(X, foo(q(W, X))), get_atts(X, foo(V)), H =.. [h, X, W], !,
	( acyclic_term(V) -> V = q(W1, X1), same(W1, W, t5), same(X1, X, t5) ; write(t5-cyclic), nl ), H = h(_, _).
r5(_, _).

t6 :- q6(_), write(t6-done), nl.
q6(A) :- r6(A, a).
r6(_, _) :- put_atts(X, foo(g(W))), get_atts(X, foo(V)), T =.. [h, X], !,
	V = g(W2), same(W2, W, t6), W2 = bound, same(W, bound, t6), T = h(X2), same(X2, X, t6).
r6(_, _).

t7 :- d7(R), R = r(Y2, _, _, _)-Y, same(Y2, Y, t7).
d7(R) :- e7(R).
e7(R) :- f7(R).
f7(R) :- put_atts(X, foo(g(Y))), get_atts(X, foo(V0)), T =.. [h, X], !, p7(V0, R0), R = R0-Y, T = h(_).
f7(none).
p7(V0, R) :- A = a, B = b, C = c, V0 = g(Y2), R = r(Y2, A, B, C).

% A value from get_atts/2 taken before its variable was bound to an older one, another attributed variable about.

t8 :- q8(_).
q8(Out) :- r8(_Z, Out).
r8(Z, Out) :- put_atts(K, foo(1)), put_atts(X, foo(g(Z))), get_atts(X, foo(V)), Out = X, !,
	V = g(Zv), Zv = bound, same(Z, bound, t8), get_atts(K, foo(_)).
r8(_, _).

t9 :- q9(_).
q9(Out) :- r9(_Z, Out).
r9(Z, Out) :- freeze(K, true), put_atts(X, foo(g(Z))), get_atts(X, foo(V)), Out = f(X), !,
	V = g(Zv), Zv = bound, same(Z, bound, t9), frozen(K, _).
r9(_, _).

% A frozen variable bound to an older one, then bound: the goal sees the binding.

t10 :- p10(_), p11(_), ( p12(_) -> write(t10-wrong) ; write(t10-failed) ), nl.
p10(X) :- freeze(V, (write(t10(woke(X))), nl)), X = V, V = 1.
p11(X) :- when(nonvar(V), (write(t10(woke(X))), nl)), X = V, V = a.
p12(X) :- dif(V, X), X = V.

t11 :- p13(_X).
p13(X) :- put_atts(V, foo(X)), X = V, get_atts(V, foo(Y)), same(Y, V, t11).

% A value from get_atts/2 kept across cuts, after its variable got new attributes and lower ones lost theirs.

t12 :- d12(3, R, []), write(t12(R)), nl.
d12(0, R, A) :- !, f12(R, A).
d12(N, R, A) :- N > 0, !, put_atts(V, foo(N)), N1 is N-1, d12(N1, R, [V|A]).
d12(_, _, _).
f12(R, A) :- put_atts(X, foo(g(Y))), get_atts(X, foo(V0)), put_atts(X, foo(h)), !, strip(A), !,
	churn(3, _), V0 = g(Y2), ( Y2 == Y -> R = same ; R = different ).
f12(none, _).
strip([]).
strip([V|Vs]) :- put_atts(V, -foo(_)), strip(Vs).
churn(0, z) :- !.
churn(N, s(A, B, C)) :- N > 0, A = a, B = b, N1 is N-1, churn(N1, C).

t13 :- a13(4, none).
a13(0, _) :- !.
a13(N, Prev) :- N > 0, put_atts(X, foo(f(Y))), get_atts(X, foo(V)), put_atts(X, foo(g)), !,
	look13(N, Prev, Y), X = N, N1 is N-1, a13(N1, e(V, Y)).
a13(_, _) :- fail.
look13(_, none, _) :- !.
look13(N, e(V, PY), Y) :- V = f(VY), ( VY == PY -> R = prev ; VY == Y -> R = this_turns ; R = other ), write(t13(N, R)), nl.

main :- t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11, t12, t13.

:- initialization(main).
