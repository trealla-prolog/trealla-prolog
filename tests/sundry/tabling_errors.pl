% An error raised inside a tabled predicate goes to the caller, as in SWI
% and XSB, and the tables it interrupts are emptied, so a later call
% starts again. It used to fail the clause that raised it: a misspelled
% goal or a time limit looked like no answers, and tnot/1 of it was true.
% Tests 1 to 26 give SWI's output, except that SWI leaves i4/1 and z14/1
% complete with the answers they had when the error was caught.

:- use_module(library(tabling)).
:- use_module(library(lists)).

:- initialization(main).

:- dynamic([f/1, bad/0, on/1]).

show(N, G, T) :-
	catch(( findall(T, G, L0), msort(L0, L), R = L ), E, ( E = error(F, _) -> R = raised(F) ; R = raised(E) )),
	write(N), write(' '), print(R), nl.

% 1. stale answers of a failed run
:- table a/1.
f(1). bad.
a(X) :- f(X).
a(_) :- bad, throw(oops).
t1 :- show('1a', a(X), X), retractall(f(_)), assertz(f(9)), retractall(bad), show('1b', a(Y), Y), show('1c', a(Z), Z).

% 2. deep in a recursion
:- table r/2.
r(X,Y) :- r(X,Z), Z < 50, ( Z =:= 20 -> throw(deep(Z)) ; true ), Y is Z+1.
r(X,X).
t2 :- show('2a', r(1,Y), Y), show('2b', r(30,Y2), Y2).

% 3. nested fresh table, caught in the outer one
:- table o3/1. :- table i3/1.
o3(X) :- catch(i3(X), E, X = caught(E)).
o3(z).
i3(1). i3(_) :- throw(in3).
t3 :- show('3a', o3(X), X), show('3b', i3(X3), X3), show('3c', o3(X4), X4).

% 4. the inner one waits on the outer one, then throws, caught
:- table o4/1. :- table i4/1.
o4(1).
o4(X) :- catch(i4(X), _, fail).
i4(X) :- o4(Y), Y < 4, X is Y+1.
i4(_) :- throw(in4).
t4 :- show('4a', o4(X), X), show('4b', o4(X2), X2), show('4c', i4(X3), X3).

% 5. mutual recursion, uncaught
:- table p5/1. :- table q5/1.
p5(1). p5(X) :- q5(X).
q5(X) :- p5(Y), Y < 5, X is Y+1.
q5(X) :- p5(Y), Y =:= 3, atom_length(X, _).
t5 :- show('5a', p5(X), X), show('5b', q5(X2), X2), show('5c', p5(X3), X3).

% 6. tnot
:- table n6/0. :- table m6/0. :- table k6/0.
m6 :- throw(in6).
n6 :- tnot(m6).
k6 :- catch(tnot(m6), in6, true).
t6 :- show('6a', n6, x), show('6b', k6, x), show('6c', n6, x).

% 7. moded
:- table d7(_,min).
d7(a,5). d7(a,3). d7(b,_) :- throw(in7). d7(a,X) :- bad7, X is foo.
:- dynamic(bad7/0).
t7 :- show('7a', d7(a,X), X), show('7b', d7(b,X2), X2), show('7c', d7(Y3,X3), Y3-X3), show('7d', d7(a,X4), X4).

% 8. ground goals stop at the first proof
:- table g8/1.
g8(1). g8(_) :- throw(in8).
t8 :- show('8a', g8(1), y), show('8b', g8(2), y), show('8c', g8(_), y).

% 9. inside findall in a tabled predicate
:- table o9/1. :- table i9/1.
o9(L) :- findall(X, i9(X), L).
i9(1). i9(_) :- throw(in9).
t9 :- show('9a', o9(X), X), show('9b', o9(X2), X2).

% 10. which tables are left
:- table a10/1. :- table b10/1.
a10(X) :- b10(X). a10(_) :- throw(in10).
b10(1). b10(2).
t10 :- show('10a', a10(X), X), ( findall(V, (current_table(V, _), (V = a10(_) ; V = b10(_))), L), length(L, N), write(N), nl ).

% 11. fixed after the failure
:- table c11/1.
:- dynamic(ok11/0).
c11(1). c11(X) :- ( ok11 -> X = 2 ; undefined_pred_11 ).
t11 :- show('11a', c11(X), X), assertz(ok11), show('11b', c11(X2), X2).

% 12. the error's own variables
:- table v12/2.
v12(X, Y) :- throw(ball(X, Y, _)).
t12 :- catch(v12(A, b), ball(P, Q, _), true), ( P == A -> write(same) ; write(other) ), write(' '), print(Q), nl.

% 13. three deep, caught in the middle
:- table x14/1. :- table y14/1. :- table z14/1.
x14(X) :- y14(X). x14(0).
y14(X) :- catch(z14(X), e14, X = mid). y14(y).
z14(X) :- x14(X). z14(_) :- throw(e14).
t13 :- show('13a', x14(X), X), show('13b', y14(X2), X2), show('13c', z14(X3), X3), show('13d', x14(X4), X4).

% 14. once and cut round a table that throws later
:- table s15/1.
s15(1). s15(2). s15(3) :- throw(in15).
t14 :- show('14a', once(s15(_)), y), show('14b', (s15(X), X = 1), X).

% 15. deep nesting of fresh tables
:- table w16/1.
w16(N) :- N > 0, M is N-1, w16(M).
w16(0) :- throw(bottom).
t15 :- show('15a', w16(500), y), show('15b', w16(3), y).

% 16. loop through negation, error in it
:- table p18/0. :- table q18/0. :- table r18/0.
p18 :- tnot(q18). q18 :- tnot(p18). q18 :- on(18), throw(e18). r18 :- catch(p18, e18, true).
t16 :- assertz(on(18)), show('16a', p18, x), show('16b', r18, x), retract(on(18)), show('16c', call_delays(p18, D), D), show('16d', r18, y).

% 17. inner waits negatively on the outer, throws, caught
:- table o19/1. :- table i19/1.
o19(X) :- catch(i19(X), e19, X = c).
o19(z).
i19(X) :- tnot(o19(k)), X = n.
i19(_) :- throw(e19).
t17 :- show('17a', o19(X), X), show('17b', o19(X2), X2).

% 18. shared table
:- table s20/1 as shared.
s20(1). s20(2) :- on(20), throw(e20). s20(3).
t18 :- assertz(on(20)), show('18a', s20(X), X), retract(on(20)), show('18b', s20(X2), X2), show('18c', s20(X3), X3).

% 19. abort by halt-less ways: a ball that isn't an error term, unbound variables in it
:- table v21/1.
v21(X) :- throw(f(X, Y, Y)).
t19 :- catch(v21(A), f(B, C, D), true), ( var(A), var(B), C == D, B \== C -> write(kept) ; write(lost) ), nl.

% 20. the moded join throws
:- table j22(_,lattice(jn/3)).
jn(A, B, C) :- ( B =:= 3 -> throw(e22) ; C is max(A, B) ).
j22(a, 1). j22(a, 2). j22(a, 3) :- on(22). j22(a, 0).
t20 :- assertz(on(22)), show('20a', j22(a, X), X), retract(on(22)), show('20b', j22(a, X2), X2).

% 21. backtracking into an answer after which the goal throws
:- table k23/1.
k23(1). k23(2). k23(3).
t21 :- show('21a', (k23(X), ( X =:= 2 -> throw(e23) ; true )), X), show('21b', k23(X2), X2).

% 22. two tables that wait on each other under a third, error in the last
:- table a24/1. :- table b24/1. :- table c24/1.
a24(X) :- b24(X). a24(0).
b24(X) :- c24(Y), X is Y+10. b24(X) :- a24(Y), Y < 3, X is Y+1.
c24(X) :- a24(X), X < 3. c24(X) :- b24(X), X =:= 2, on(24), throw(e24).
t22 :- show('22a', a24(X), X), abolish_all_tables, assertz(on(24)), show('22b', a24(X2), X2), show('22c', c24(X3), X3), retract(on(24)), show('22d', a24(X4), X4).

% 23. undefined/0 and a throw
:- table u25/0.
u25 :- undefined. u25 :- throw(e25).
t23 :- show('23a', u25, x).

% 24. findall, forall and \+ inside the worker
:- table w26/1. :- table z26/1.
z26(1). z26(_) :- throw(e26).
w26(a) :- \+ z26(5). w26(b) :- forall(z26(X), X > 0).
t24 :- show('24a', w26(a), x), show('24b', w26(b), x), show('24c', catch(w26(a), e26, true), x).

% 25. answers already given stay given
:- table g27/1.
g27(X) :- member(X, [1,2,3]).
t25 :- show('25a', (g27(X), catch(throw(x), x, true)), X).

% 26. setof inside a tabled predicate with none
:- table s28/1.
s28(L) :- setof(X, member(X, []), L). s28(none).
t26 :- show('26a', s28(X), X).

% 27. a time limit
:- table l27/1.
l27(X) :- spin(0), X = 1.
l27(2).
spin(N) :- M is N+1, spin(M).
t27 :- catch(call_with_time_limit(0.1, findall(X, l27(X), L)), error(time_limit_exceeded(_, _), _), L = stopped), write(L), nl.

main :-
	member(T, [t1,t2,t3,t4,t5,t6,t7,t8,t9,t10,t11,t12,t13,t14,t15,t16,t17,t18,t19,t20,t21,t22,t23,t24,t25,t26,t27]),
	( catch(T, E, (write(T-E), nl)) -> true ; write(T-failed), nl ),
	fail.
main.
