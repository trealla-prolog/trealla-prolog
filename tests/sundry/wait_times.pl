% thread_get_message/3's timeout(T) took a negative T as no timeout at all and waited for ever; as in SWI, zero or
% less now doesn't wait. A rational time was read by its pointer, so sleep(1 rdiv 20) slept for years.

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true)
	->	forall(member(O, [timeout(-1), timeout(-0.5), timeout(0)]),
			((thread_get_message(main, _, [O]) -> R = got ; R = failed), writeq(O-R), nl))
	;	forall(member(O, [timeout(-1), timeout(-0.5), timeout(0)]), (writeq(O-failed), nl))
	),
	X is 1 rdiv 20, get_time(A0), sleep(X), get_time(A1), D is A1 - A0,
	(D < 2 -> writeln(sleep_rational_ok) ; writeln(sleep_rational_slow)),
	Y is -1 rdiv 2, catch(sleep(Y), error(E, _), true), writeq(E), nl.
