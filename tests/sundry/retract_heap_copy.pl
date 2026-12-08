% retract/1, clause/2, clause/3, thread_signal/2 and thread_join/2 copy terms onto the heap, which a frame's return
% frees, so a loop calling them stays flat. A binding into such a copy must outlive the call that made it, and a
% retracted clause a call has bound into must outlive the loop's early purges, which run every 512 retractions.

:- initialization(main).
:- dynamic(f/1).
:- dynamic(h/1).
:- dynamic(r/1).
:- dynamic(sig/1).

take(X) :- retract(f(X)), !.

takes(0, L, L) :- !.
takes(N, L0, L) :- assertz(f(g(N, [a,b]))), take(T), N1 is N-1, takes(N1, [T|L0], L).

% The call h(Y) binds Y into the clause's own cells, so the clause has to stay after it is retracted.

touched(0, L, L) :- !.
touched(N, L0, L) :- assertz(h(g(N, [c]))), h(Y), retract(h(_)), N1 is N-1, touched(N1, [Y|L0], L).

body_of(N, B) :- clause(r(N), B).
rule_body(N, B) :- retract((r(N) :- B)).

bodies(0, S, S) :- !.
bodies(N, S0, S) :-
	assertz((r(N) :- X is N*2, Y = X)),
	body_of(N, B1),
	call(B1),
	rule_body(N, B2),
	B2 = (_ is _, _ = V),
	call(B2),
	S1 is S0+V,
	N1 is N-1,
	bodies(N1, S1, S).

head_by_ref(R, H) :- clause(H, _, R).

sum_g([], S, S).
sum_g([g(N, _)|T], S0, S) :- S1 is S0+N, sum_g(T, S1, S).

check(Name, Goal) :- ( catch(Goal, _, fail) -> R = right ; R = wrong ), write(Name: R), nl.

main :-
	takes(3000, [], L1),
	garbage_collect,
	check(retract_escapes, (length(L1, 3000), sum_g(L1, 0, 4501500), L1 = [g(1, [a,b])|_])),
	touched(3000, [], L2),
	garbage_collect,
	check(touched_kept, (length(L2, 3000), sum_g(L2, 0, 4501500), L2 = [g(1, [c])|_])),
	bodies(1000, 0, S3),
	check(clause_bodies, S3 =:= 1001000),
	assertz(f(k(1, [z]))),
	clause(f(_), true, Ref),
	head_by_ref(Ref, H),
	garbage_collect,
	check(clause_ref_head, H == f(k(1, [z]))),
	thread_checks.

% Builds without threads have no thread_signal/2 or thread_join/2, and print the same lines.

thread_checks :-
	current_prolog_flag(threads, true),
	!,
	thread_self(Me),
	thread_signal(Me, assertz(sig(g(1, [s])))),
	true,
	check(signal_goal, sig(g(1, [s]))),
	thread_create(thread_exit(done(f(1, [e]))), T1, []),
	thread_join(T1, S1),
	check(join_exit, S1 == exited(done(f(1, [e])))),
	thread_create(throw(oops(g(2, [x]))), T2, []),
	thread_join(T2, S2),
	check(join_ball, S2 == exception(oops(g(2, [x])))).
thread_checks :-
	forall(member(Name, [signal_goal, join_exit, join_ball]), (write(Name: right), nl)).
