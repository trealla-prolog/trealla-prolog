% The stack_limit flag, as in SWI: a query whose stacks pass it gets resource_error(stack). Only a thread had a limit,
% so endless recursion in the program itself, as by X = (true, call(X)), took all of memory. The default is half of it.

:- initialization(main).

:- current_prolog_flag(stack_limit, N), (integer(N), N >= 0 -> true ; write(bad_default(N)), nl).

% A directive's holds for the program too.

:- set_prolog_flag(stack_limit, 8000000).

deep(0) :- !.
deep(N) :- N1 is N-1, deep(N1), true.

grow(L) :- grow([x|L]).

run(call, X) :- X = call(X).
run(conjunction, X) :- X = (true, call(X)).
run(once, X) :- X = (true, once(X)).
run(frames, deep(100000000)).
run(heap, grow([])).
run(collected, findall(X, (repeat, X = f(_, _, _)), _)).
run(length, (repeat, length(L, 1000000), L = [])).
run(within, deep(1000)).
run(engine, (engine_create(x, deep(100000000), E), engine_next(E, _))).
run(task, (task_call(catch(deep(100000000), error(E, _), (writeq(in_task(E)), nl))), task_wait)).
run(cleanup, setup_call_cleanup(true, deep(100000000), (write(cleaned), nl))).

try(K) :-
	run(K, G),
	(catch(G, error(E, _), true) -> true ; E = failed),
	(var(E) -> R = ok ; R = E),
	writeq(K-R), nl.

set(V0) :-
	V is V0,
	catch((set_prolog_flag(stack_limit, V), current_prolog_flag(stack_limit, W), R = W), error(E, _), R = E),
	writeq(set(V0)-R), nl.

main :-
	current_prolog_flag(stack_limit, N0), writeq(N0), nl,
	forall(member(K, [call, conjunction, once, frames, heap, collected, within, engine, task, cleanup]), try(K)),
	findall(E, (between(1, 20, _), run(conjunction, X), catch(X, error(E, _), true)), Es), sort(Es, S), writeq(S), nl,
	set(-1), set(-(2^70)), set(2^70), set(1.5), set(0),
	forall(current_prolog_flag(stack_limit, N), (writeq(N), nl)),
	catch(set_prolog_flag(stack_limit, infinite), error(E2, _), true), writeq(E2), nl,
	try(within),
	set(40000000),
	forall((current_prolog_flag(F, V), F == stack_limit), (writeq(F-V), nl)).
