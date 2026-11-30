% cpu_count_performance is a read-only positive integer; there is no cpu_count flag, as a pool that wide is slower.

:- initialization(main).

main :-
	current_prolog_flag(cpu_count_performance, P),
	(	integer(P), P >= 1 -> R = ok ; R = bad(P) ),
	format("count: ~w~n", [R]),
	catch(set_prolog_flag(cpu_count_performance, 1), error(E, _), true),
	format("set: ~q~n", [E]),
	findall(F, (current_prolog_flag(F, _), memberchk(F, [cpu_count, cpu_count_performance])), Fs),
	format("listed: ~q~n", [Fs]),
	catch(current_prolog_flag(cpu_count, _), error(E2, _), true),
	format("cpu_count: ~q~n", [E2]).
