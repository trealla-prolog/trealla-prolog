:- initialization(main).

% What a thread ends with, a ball or thread_exit/1's term, as thread_join/2 and thread_property/2 give it. The status
% took the term's first variable for the caller's first, and so on: with A bound to hello, f(_) read f(hello). And a
% cyclic ball lost its cycle in both.

t(N, G) :- write(N), write(': '), ( catch(G, E, (write(ball(E)), nl, fail)) -> write(ok) ; write(wrong) ), nl.

ended(T, S) :- repeat, thread_property(T, status(S0)), S0 \== running, !, thread_property(T, status(S)).

check :-
	A = hello, B = world,
	thread_create(throw(f(_,_,_)), T1, []),
	t(status, (ended(T1, exception(S1)), S1 = f(C1,D1,E1), var(C1), C1 \== D1, D1 \== E1, C1 = 1, D1 = 2, E1 = 3)),
	t(status_unifies, thread_property(T1, status(exception(f(1,2,3))))),
	t(status_enumerated, (findall(P, thread_property(T1, P), Ps), Ps = [_|_], \+ \+ (append_(_, [status(exception(f(C2,_,_)))|_], Ps), var(C2)))),
	t(join, (thread_join(T1, exception(f(C3,D3,_))), var(C3), C3 \== D3)),
	thread_create(thread_exit(g(V4,V4,_)), T2, []),
	t(exited, (ended(T2, exited(g(C4,D4,E4))), var(C4), C4 == D4, C4 \== E4)),
	thread_join(T2, _),
	thread_create((X5 = f(X5,V5,V5), throw(X5)), T3, []),
	t(cyclic_status, (ended(T3, exception(S5)), S5 = f(C5,D5,E5), C5 == S5, D5 == E5, var(D5))),
	t(cyclic_join, (thread_join(T3, exception(S6)), S6 = f(C6,D6,E6), C6 == S6, D6 == E6, var(D6))),
	t(untouched, (A-B) == (hello-world)).

append_([], L, L).
append_([H|T], L, [H|R]) :- append_(T, L, R).

lines([status,status_unifies,status_enumerated,join,exited,cyclic_status,cyclic_join,untouched]).

main :-
	(	current_prolog_flag(threads, true) -> check
	;	lines(Ls), ( append_(_, [L|_], Ls), write(L), write(': ok'), nl, fail ; true )		% a build without them
	),
	halt.
