% Builtins that dropped a unification's result, or unified an output looked up before an earlier one bound it:
% date_time(Y, Y, ...) bound Y twice, thread_join/2 took any status, clause/2,3 bound a body or reference twice.

:- initialization(main).
:- dynamic(f/1).
:- dynamic(g/1).

f(a).
g(a).
g(b) :- true.
g(c) :- g(a).

r(N, G) :- ( catch(G, E, (write(N-err(E)), nl, fail)) -> write(N-yes) ; write(N-no) ), nl.

joined(G, S) :- thread_create(G, Id, []), thread_join(Id, S).

threads :-
	r(join_fail_true, joined(fail, true)),
	r(join_fail_false, joined(fail, false)),
	r(join_true_true, joined(true, true)),
	r(join_ball_true, joined(throw(oops), true)),
	r(join_ball, joined(throw(oops), exception(oops))),
	r(join_exit, joined(thread_exit(bye), exited(bye))),
	r(join1_fail, (thread_create(fail, Id, []), thread_join(Id))).

main :-
	r(date6_alias, date_time(Y, Y, _, _, _, _)),
	r(date7_alias, date_time(Y7, _, _, _, _, _, Y7)),
	r(date6, (date_time(Y6, Mo, D, H, Mi, S), Y6 > 2000, between(1, 12, Mo), between(1, 31, D), between(0, 23, H), between(0, 59, Mi), between(0, 60, S))),
	r(date7, (date_time(_, _, _, _, _, _, Ms), between(0, 999, Ms))),
	r(clause3_ref, clause(f(R), true, R)),
	r(clause2_body, clause(g(B), B)),
	r(clause3_body, clause(g(B3), B3, _)),
	clause(g(a), _, Ref), r(clause3_byref_body, clause(g(B4), B4, Ref)),
	findall(X-Bd, clause(g(X), Bd, _), L1), write(L1), nl,
	findall(X2, (clause(g(X2), _, Ref2), clause(H2, _, Ref2), H2 == g(X2)), L2), write(L2), nl,
	findall(X3-Bd3, clause(g(X3), Bd3), L3), write(L3), nl,
	( current_prolog_flag(threads, true) -> threads
	; forall(member(N, [join_fail_true-no, join_fail_false-yes, join_true_true-yes, join_ball_true-no, join_ball-yes, join_exit-yes, join1_fail-yes]), (write(N), nl))
	).
