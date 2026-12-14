% format/2's ~k writes as write_canonical/1, so '$VAR'(N) prints as itself, as in SWI and GNU. It printed B.

:- initialization(main).

main :-
	T = f('$VAR'(1), '$VAR'('N'), 'a b'),
	format("~k~n", [T]),
	write_canonical(T), nl,
	format("~q~n", [T]),
	format(atom(A), "~k", [T]),
	write(A), nl.
