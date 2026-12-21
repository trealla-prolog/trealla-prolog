% set_seed/1 took a bigint's pointer for the seed, so two equal bigint seeds gave different numbers.

:- initialization(main).

main :-
	X1 is 2^100, X2 is 2^100,
	set_seed(X1), random(R1), set_seed(X2), random(R2),
	(R1 == R2 -> writeln(same) ; writeln(differs)),
	X3 is 2^100 + 1,
	set_seed(X3), random(R3),
	(R3 == R1 -> writeln(same) ; writeln(differs)).
