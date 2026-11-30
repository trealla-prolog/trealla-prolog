% cpu_count and cpu_count_performance are read-only positive integers, the second no more than the first.

:- initialization(main).

main :-
	current_prolog_flag(cpu_count, N),
	current_prolog_flag(cpu_count_performance, P),
	(	integer(N), N >= 1, integer(P), P >= 1, P =< N -> R = ok ; R = bad(N, P) ),
	format("counts: ~w~n", [R]),
	forall(member(F, [cpu_count, cpu_count_performance]),
		(	catch(set_prolog_flag(F, 1), error(E, _), true),
			format("~w: ~q~n", [F, E])
		)),
	findall(F, (current_prolog_flag(F, _), memberchk(F, [cpu_count, cpu_count_performance])), Fs),
	format("listed: ~q~n", [Fs]).
