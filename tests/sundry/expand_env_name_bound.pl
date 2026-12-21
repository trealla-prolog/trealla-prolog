% absolute_file_name/3 with expand(true) copied a $NAME into a PATH_MAX buffer under a bound two bytes too loose, so
% a long name wrote past it (seen under ASan). A name too long for the buffer now names no variable.

:- initialization(main).

main :-
	length(L, 5000), maplist(=(0'a), L), atom_codes(N, L), atom_concat('$', N, F),
	catch(absolute_file_name(F, _, [expand(true)]), error(E, _), true),
	(E = existence_error(environment_variable, _) -> writeln(existence_error) ; writeq(E), nl).
