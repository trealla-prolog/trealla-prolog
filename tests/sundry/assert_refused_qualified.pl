% Asserting M:Clause for a static procedure is refused and lets go of the atoms the clause held, built at runtime
% or not, where those past the qualifier leaked. The atoms stay usable afterwards.

:- initialization(main).

main :-
	forall(between(1, 50, I), (
		atomic_concat('mod_built_at_runtime_and_long_enough_', I, M),
		atomic_concat('atom_built_at_runtime_and_long_enough_', I, A),
		catch(assertz(M:atom_length(A, 1)), error(E1, _), true),
		catch(assertz((M:atom_length(A, 1) :- true)), error(E2, _), true),
		catch(assertz(foo:atom_length(A, 1)), error(E3, _), true),
		atom_length(A, L), atom_length(M, LM),
		(	I =:= 50 -> writeq([E1, E2, E3, L, LM]), nl ; true )
	)).
