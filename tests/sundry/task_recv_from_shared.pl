% task_recv/2's from(Pid) when the pattern also binds Pid: the sender is
% checked against that binding, so a message naming another is left.

:- initialization(main).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

main :-
	task_self(Me),
	task_send(Me, m(other)), task_send(Me, m(Me)),
	( task_recv(m(P), [from(P), timeout(1)]) -> R1 = P ; R1 = none ),
	report(mismatch_skipped, R1, Me),
	( task_recv(m(L), [timeout(0)]) -> R2 = L ; R2 = none ),
	report(mismatch_left, R2, other),
	task_send(Me, n(Me)),
	( task_recv(n(Q), [from(Q), timeout(1)]) -> R3 = Q ; R3 = none ),
	report(match_taken, R3, Me),
	task_send(Me, k(other)),
	( task_recv(k(X), [from(X), timeout(0.05)]) -> R4 = X ; R4 = none ),
	( task_recv(k(Y), [timeout(0)]) -> R5 = Y ; R5 = none ),
	report(only_mismatch_waits, R4-R5, none-other).
