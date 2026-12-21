% atom_length/2 took only a small integer as the length, so a bigint was type_error(integer, N) though it is one.
% As in SWI and Scryer, no atom is that long, so it fails; a negative one is domain_error(not_less_than_zero).

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	X is 10^20, t(atom_length(abc, X)),
	Y is -(10^20), t(atom_length(abc, Y)),
	t(atom_length(abc, 3)),
	t(atom_length(abc, -1)),
	t(atom_length(abc, a)),
	t((atom_length(abc, L), L == 3)).
