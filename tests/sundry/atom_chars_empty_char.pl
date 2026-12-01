% '' is no character, but atom_chars/2 took it as one: the atom ended at it, and once atoms kept a NUL it held a NUL.
% ISO 8.16.4.3 and SWI, Scryer and GNU raise type_error(character, ''). The NUL character itself is still a character.

:- initialization(main).

t(Label, Goal, Out) :-
	(	catch(Goal, error(E, _), Out = E)
	->	( var(Out) -> Out = succeeded ; true )
	;	Out = failed
	),
	writeq(Label-Out), nl.

main :-
	t(alone, atom_chars(_, ['']), O1),
	t(inside, atom_chars(_, [a, '', b]), O2),
	t(bound_atom, atom_chars(ab, [a, '', b]), O3),
	t(nul_char, (atom_chars(A, [a, '\x0\', b]), atom_codes(A, Cs)), Cs),
	t(empty_list, atom_chars(E, []), E),
	halt.
