% A cut inside M:G cuts the clause, as without the qualifier and as in SWI, consulted or asserted;
% a goal that was a variable in the clause is called as call/1 would, and its cut stays inside.

:- use_module(library(lists)).

c1(X) :- user:(member(X,[1,2,3]), !).
c1(4).
c2(X) :- G = (member(X,[1,2,3]), !), user:G.
c2(4).
c3(X) :- user:(lists:(member(X,[1,2,3]), !)).
c3(4).
c4(X) :- ( user:(member(X,[1,2,3]), !) ; X = 5 ).
c4(4).
c5(X) :- ( true -> user:(member(X,[1,2,3]), !) ; true ).
c5(4).
c6(X) :- user:(member(X,[1,2,3]), !), X > 0.
c6(4).
c7(X) :- user:(member(X,[1,2,3]), !, X > 1).
c7(4).
c8(X) :- M = user, M:(member(X,[1,2,3]), !).
c8(4).
c9(X) :- ( user:(member(X,[1,2,3]), !) -> true ; true ).
c9(4).
c10(X) :- \+ \+ user:(member(X,[1,2,3]), !), member(X, [7,8]).
c10(4).
c11(X) :- call(user:(member(X,[1,2,3]), !)).
c11(4).
c12(L) :- findall(X, user:(member(X,[1,2,3]), !), L).
c12([]).
c13(X) :- user:(member(X,[1,2,3]), user:(!)).
c13(4).
c14(X) :- user:(user:member(X,[1,2,3]), !).
c14(4).
c15(X) :- user:((member(X,[1,2,3]), !) ; X = 9).
c15(4).
c16(X) :- G = user:(member(X,[1,2,3]), !), G.
c16(4).
c17(X) :- once(user:(member(X,[1,2,3]), !)) ; X = 6.
c17(4).
c18(X) :- user:(member(X,[1,2,3]) -> ! ; true).
c18(4).
c19(X) :- catch(user:(member(X,[1,2,3]), !), _, true).
c19(4).
c20(X) :- user:(member(X,[1,2,3]), !), user:(member(Y,[a,b]), !), X-Y = X-_.
c20(4).

src((a1(X) :- user:(member(X,[1,2,3]), !))).
src(a1(4)).
src((a2(X) :- G = (member(X,[1,2,3]), !), user:G)).
src(a2(4)).
src((a3(X) :- user:(lists:(member(X,[1,2,3]), !)))).
src(a3(4)).
src((a4(X) :- ( user:(member(X,[1,2,3]), !) ; X = 5 ))).
src(a4(4)).
src((a5(X) :- ( true -> user:(member(X,[1,2,3]), !) ; true ))).
src(a5(4)).
src((a6(X) :- user:(member(X,[1,2,3]), !), X > 0)).
src(a6(4)).
src((a7(X) :- user:(member(X,[1,2,3]), !, X > 1))).
src(a7(4)).
src((a8(X) :- M = user, M:(member(X,[1,2,3]), !))).
src(a8(4)).
src((a9(X) :- ( user:(member(X,[1,2,3]), !) -> true ; true ))).
src(a9(4)).
src((a10(X) :- \+ \+ user:(member(X,[1,2,3]), !), member(X, [7,8]))).
src(a10(4)).
src((a11(X) :- call(user:(member(X,[1,2,3]), !)))).
src(a11(4)).
src((a12(L) :- findall(X, user:(member(X,[1,2,3]), !), L))).
src(a12([])).
src((a13(X) :- user:(member(X,[1,2,3]), user:(!)))).
src(a13(4)).
src((a14(X) :- user:(user:member(X,[1,2,3]), !))).
src(a14(4)).
src((a15(X) :- user:((member(X,[1,2,3]), !) ; X = 9))).
src(a15(4)).
src((a16(X) :- G = user:(member(X,[1,2,3]), !), G)).
src(a16(4)).
src((a17(X) :- once(user:(member(X,[1,2,3]), !)) ; X = 6)).
src(a17(4)).
src((a18(X) :- user:(member(X,[1,2,3]) -> ! ; true))).
src(a18(4)).
src((a19(X) :- catch(user:(member(X,[1,2,3]), !), _, true))).
src(a19(4)).
src((a20(X) :- user:(member(X,[1,2,3]), !), user:(member(Y,[a,b]), !), X-Y = X-_)).
src(a20(4)).

show(P) :-
	forall(member(N, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 15, 16, 17, 18, 19, 20]),
		( number_codes(N, Cs), atom_codes(A, Cs), atom_concat(P, A, F), G =.. [F, X], findall(X, G, L),
		  write(F-L), nl )),
	atom_concat(P, '12', F12), G12 =.. [F12, L12], findall(L12, G12, Ls), write(F12-Ls), nl.

big :- assertz((b(X) :- user:(member(X,[1,2,3]), !))), forall(between(1, 600, I), assertz(b(I))),
	assertz((bn(X) :- user:(member(X,[1,2,3]), user:(lists:(!))))), forall(between(1, 600, I), assertz(bn(I))),
	findall(X, b(X), L), length(L, N), findall(X, bn(X), L2), length(L2, N2), write(big(N, N2)), nl.

:- initialization((show(c), forall(src(C), assertz(C)), show(a), big)).
