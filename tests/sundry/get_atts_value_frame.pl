% get_atts/2 and put_atts(V, -foo(X)) gave a value out of the attribute block, which names variables by frame index,
% with the empty slot's leftover context, taken for a permanent term: an escape shared it as it was, and once the frame
% went its variables read the next call's slots. A cut moving the frame down left such a value naming its old place.

:- initialization(main).

:- use_module(library(atts)).

:- attribute foo/1.

verify_attributes(_, _, []).

nv(Vs) :- Vs = [].
p(A, B, C, D, R) :- A = a, B = b, C = c, D = d, R = r.

% Returned with no cut and no tail call, then the frame reused.

q1(O) :- put_atts(L, foo(g(L))), get_atts(L, foo(K)), O = K-L, true.
t1 :- q1(K-E), p(_, _, _, _, _), K = g(E1), ( E1 == E -> write(t1(same)) ; write(t1(different)) ), nl.

q2(V) :- _W = w, put_atts(Z, foo(f(Z))), get_atts(Z, foo(V)), put_atts(Z, -foo(_)).
t2 :- q2(V), nv(_), V = f(Q), ( var(Q) -> write(t2(var)) ; write(t2(nonvar)) ), nl.

q3(V) :- _W = w, put_atts(Z, foo(f(Z))), put_atts(Z, -foo(V)).
t3 :- q3(V), nv(_), V = f(Q), ( var(Q) -> write(t3(var)) ; write(t3(nonvar)) ), nl.

% Kept in a slot past a cut that moves the frame down.

r4(Z, Out, _) :- put_atts(X, foo(g(Z))), get_atts(X, foo(V)), Out = X, !, V = g(Zv),
	( Zv == Z -> B = ok ; Zv == Out -> B = out ; B = other ), write(t4(B)), nl.
q4(Out) :- r4(_Z, Out, a).
t4 :- q4(Out), Out = o.

r5(R, Z, W) :- put_atts(X, foo(g(Z, X))), get_atts(X, foo(V0)), W = X, !,
	churn(3, _), V0 = g(Z2, X2), ( Z2 == Z, X2 == X -> R = same ; R = different ).
r5(none, _, _).
q5(R) :- r5(R, _Z, _W).
t5 :- q5(R), write(t5(R)), nl.

churn(0, z) :- !.
churn(N, s(A, B, C)) :- N > 0, A = a, B = b, N1 is N-1, churn(N1, C).

main :- t1, t2, t3, t4, t5.
