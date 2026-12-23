% thread_create/3's stack_limit(Bytes), as in SWI: a thread that grows past
% it gets resource_error(stack), catchable or ending the thread with it, the
% solutions findall/3 is collecting counted. Without the option the stack_limit
% flag holds, and in a thread with a limit of its own the flag is that limit.

:- initialization(main).

:- dynamic(got/1).

deep(0) :- !.
deep(N) :- N1 is N-1, deep(N1), true.

grow(N) :- length(L, N), maplist(=(x), L), N2 is N*2, grow(N2).

% The error was raised again after the catch/3 that took it, if making its term needed a new heap page: that was
% checked against the limit with the stacks not yet unwound. So limits of many sizes, for the pages to fall anywhere.

once_only(K) :- catch(over(K), error(resource_error(stack), _), true), after(20).

over(deep) :- deep(100000000).
over(list) :- longer([]).

longer(L) :- longer([x|L]).

after(0) :- !.
after(N) :- atom_length(abc, _), N1 is N-1, after(N1).

escapes(L, K) :-
	thread_create(once_only(K), T, [stack_limit(L)]),
	thread_join(T, S),
	S \== true.

% And after a big findall/3, a small one counted as much again.

big_then_small :-
	catch(findall(X, (repeat, X = f(_, _, _)), _), error(_, _), true),
	findall(N, (member(N, [1, 2]), deep(20000)), L),
	writeq(small(L)), nl.

in_thread(G, Opts) :- thread_create(G, T, Opts), thread_join(T, _).

flag(Which) :- current_prolog_flag(stack_limit, N), writeq(Which-N), nl.

main :-
	thread_create(catch(deep(10000000), error(F, _), assertz(got(F))), T1, [stack_limit(8000000)]),
	thread_join(T1, S1),
	( retract(got(G1)) -> true ; G1 = none ),
	writeq(caught(G1, S1)), nl,
	thread_create(grow(1000), T2, [stack_limit(8000000)]),
	thread_join(T2, S2),
	( S2 = exception(error(E2, _)) -> writeq(uncaught(E2)) ; writeq(S2) ), nl,
	thread_create(deep(1000), T3, [stack_limit(8000000)]),
	thread_join(T3, S3),
	writeq(within(S3)), nl,
	thread_create(catch(findall(X, between(1, 3000000, X), _), error(F5, _), assertz(got(F5))), T5, [stack_limit(8000000)]),
	thread_join(T5, S5),
	( retract(got(G5)) -> true ; G5 = none ),
	writeq(collected(G5, S5)), nl,
	catch(thread_create(true, _, [stack_limit(foo)]), error(E4, _), true),
	writeq(E4), nl,
	findall(L-K, (between(1, 40, I), L is 1000000 + I*150000, member(K, [deep, list]), escapes(L, K)), Es),
	writeq(escaped(Es)), nl,
	in_thread(big_then_small, [stack_limit(8000000)]),
	set_prolog_flag(stack_limit, 8000000),
	in_thread((flag(shared), catch(deep(10000000), error(E6, _), true), writeq(E6), nl), []),
	in_thread((flag(own), set_prolog_flag(stack_limit, 5000000), flag(own)), [stack_limit(9000000)]),
	in_thread((flag(none), deep(200000), writeq(unlimited), nl), [stack_limit(0)]),
	flag(main).
