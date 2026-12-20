% char_type/2's ISO classes as Scryer has them: binary_digit, control, symbolic_control and symbolic_hexadecimal never
% succeeded; alpha and alnum take _; solo has , and ;; graphic_token has \; prolog has layout; NUL is a character.

:- initialization(main).
:- use_module(library(charsio)).

main :-
	forall(member(T, [alpha, alnum, binary_digit, control, graphic, graphic_token, meta, prolog, solo, symbolic_control, symbolic_hexadecimal]),
		(	findall(C, (between(0, 127, C), char_code(Ch, C), char_type(Ch, T)), Cs),
			write(T), write(': '), write(Cs), nl
		)),
	char_code(Nul, 0),
	findall(T, (member(T, [ascii, octet, control, prolog]), char_type(Nul, T)), Ts), write(nul(Ts)), nl,
	(catch(must_be(character, Nul), _, fail) -> write(nul_is_character) ; write(nul_not_character)), nl,
	findall(T, (member(T, [control, symbolic_control, graphic, solo, meta]), char_type('ā', T)), Ts2), write(a_macron(Ts2)), nl.
