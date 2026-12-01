% '' is no character, but atom_chars/2 took it as one: the atom ended at it, and once atoms kept a NUL it held a NUL.
% ISO 8.16.4.3 and SWI, Scryer and GNU raise type_error(character, ''). The NUL character itself is still a character.
% number_chars/2 took '' as one too, then refused it as a syntax error; ISO 8.16.7.3 has the same type_error.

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
	t(number_chars_alone, number_chars(_, ['']), O4),
	t(number_chars_inside, number_chars(_, ['1', '']), O5),
	t(number_chars_nul_is_a_char, number_chars(_, ['1', '\x0\']), O6),
	t(number_chars_ok, number_chars(N, ['1', '2']), N),
	halt.
