% task_recv/2's any(Patterns) takes the earliest message that matches any pattern, and from(F) gives or filters on the sender.

:- initialization(main).
:- dynamic(heard/1).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).
drain(L) :- ( task_recv(M) -> L = [M|T], drain(T) ; L = [] ).

% A directive that never called task_self/1 still gets an answerable id when it sends.
listener :- task_recv(ping, [from(F), timeout(5)]), assertz(heard(F)), task_send(F, pong).
:- task_create(listener, L), task_send(L, ping),
	( task_recv(pong, [timeout(5)]) -> assertz(heard(pong)) ; assertz(heard(no_pong)) ),
	task_wait.

main :-
	task_self(Me),
	forall(member(X, [c, b, a]), task_send(Me, X)),
	task_recv(M1, [any([a, b])]), drain(L1),
	report(earliest_message_wins, M1/L1, b/[c, a]),
	task_send(Me, t(1)),
	task_recv(_, [any([t(X), t(Y)])]),
	( var(Y) -> Tie = X ; Tie = both ), report(first_pattern_breaks_a_tie, Tie, 1),
	forall(member(X2, [x1, y, x2]), task_send(Me, X2)),
	task_recv(y, [any([_])]), drain(L3),
	report(first_argument_filters_too, L3, [x1, x2]),
	( task_recv(_, [any([]), timeout(0.02)]) -> R4 = got ; R4 = timeout ),
	report(empty_any_times_out, R4, timeout),
	err(task_recv(_, [any(foo)]), E1), report(any_not_a_list, E1, type_error(list, foo)),
	err(task_recv(_, [any(_)]), E2), report(any_unbound, E2, instantiation_error),
	err(task_recv(_, [any([a|_])]), E3), report(any_partial_list, E3, instantiation_error),
	err(task_recv(_, [from(foo)]), E4), report(from_not_an_integer, E4, type_error(integer, foo)),
	task_create(task_send(Me, hello), T1),
	task_recv(hello, [from(F1), timeout(5)]),
	report(from_gives_the_sender, F1, T1),
	task_create((task_yield, task_send(Me, m(one))), A),
	task_create(task_send(Me, m(two)), B),
	task_recv(m(W), [from(A), timeout(5)]), drain(L5),
	report(from_filters_on_the_sender, W/L5, one/[m(two)]),
	ignore(B = B),
	task_wait,
	findall(H, heard(H), Hs), Hs = [Id|Rest],
	( integer(Id), Id > 0 -> Named = named ; Named = Id ),
	report(unregistered_sender_answerable, Named/Rest, named/[pong]).
