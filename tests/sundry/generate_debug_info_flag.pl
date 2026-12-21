% generate_debug_info could be set to anything but not read: current_prolog_flag/2 raised domain_error(prolog_flag),
% so SWI code that saves and restores it broke. As in SWI it is true or false, true to start with.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t((current_prolog_flag(generate_debug_info, V0), writeq(V0), nl)),
	t(set_prolog_flag(generate_debug_info, false)),
	t((current_prolog_flag(generate_debug_info, V1), writeq(V1), nl)),
	t(set_prolog_flag(generate_debug_info, foo)),
	t(set_prolog_flag(generate_debug_info, true)),
	t((current_prolog_flag(F, V2), F == generate_debug_info, writeq(V2), nl)).
