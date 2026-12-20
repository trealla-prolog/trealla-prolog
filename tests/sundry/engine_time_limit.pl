% An engine's call_with_time_limit/2 timer was on its thread's list whether it ran or not, so it fired in the caller
% while the engine sat at engine_yield/1 inside the limit, and after engine_destroy/1. Run by a created thread, an
% engine polled the main thread's timers, so a limit around engine_next/2 there never stopped it. As SWI, but for the
% error term.

:- initialization(main).

% Suspended inside its limit, then destroyed: neither fires in the caller.
t(suspended) :- engine_create(x, (call_with_time_limit(0.2, (engine_yield(y), sleep(1))) ; true), E),
	engine_next(E, y), sleep(0.4), engine_destroy(E).
t(destroyed) :- engine_create(x, (call_with_time_limit(0.2, (engine_yield(y), sleep(1))) ; true), E),
	engine_next(E, y), engine_destroy(E), sleep(0.4).

% Its own limit fires in it, while it runs or when it resumes past the deadline.
t(own) :- engine_create(R, catch(call_with_time_limit(0.2, (repeat, fail)), R, true), E),
	engine_next(E, error(time_limit_exceeded(_, _), _)).
t(resumed) :- engine_create(R, catch(call_with_time_limit(0.2, (engine_yield(y), R = finished)), R, true), E),
	engine_next(E, y), sleep(0.4), engine_next(E, error(time_limit_exceeded(_, _), _)).

% The asker's limit stops it, on the main thread and on a created one.
t(outer) :- engine_create(x, (repeat, fail), E),
	catch(call_with_time_limit(0.2, engine_next(E, _)), error(time_limit_exceeded(_, _), _), true).
t(thread) :-
	(	current_prolog_flag(threads, true)
	->	get_time(T0),
		thread_create((engine_create(x, (repeat, fail), E),
			catch(call_with_time_limit(0.2, engine_next(E, _)), error(time_limit_exceeded(_, _), _), true)), Id),
		thread_join(Id, true),
		get_time(T1),
		T1 - T0 < 5
	;	true
	).

main :-
	forall(member(T, [suspended, destroyed, own, resumed, outer, thread]),
		(catch(call_with_time_limit(10, t(T)), Err, (write(T-Err), nl, fail)) -> writeln(T-ok) ; writeln(T-failed))).
