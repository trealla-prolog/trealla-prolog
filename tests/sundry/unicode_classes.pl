% Non-ASCII characters are classified from Unicode itself (src/utf8.c, made by util/gen_unicode.py), not the C
% library, so the reader and writer agree with each other and on every platform. A digit other than 0-9 (Nd) or a
% combining mark can't start a name, as in SWI and Scryer, and writeq quotes an atom starting with one; marks
% continue a name (a decomposed a-grave); layout is Unicode's White_Space. char_type/2's alnum and numeric take
% any decimal digit, decimal_digit only 0-9, as in Scryer (FreeBSD's and Windows' iswdigit() differ).

:- initialization(main).
:- use_module(library(charsio)).

p(T) :- var(T), !, write('_').
p(T) :- atom(T), !, atom_codes(T, Cs), write(Cs).
p(T) :- compound(T), !, T =.. [F|As], p(F), write('('), ps(As), write(')').
p(T) :- writeq(T).
ps([A]) :- !, p(A).
ps([A|As]) :- p(A), write(','), ps(As).

rd(Cs) :-
	append(Cs, [0' , 0'.], Cs1), atom_codes(A, Cs1),
	write(Cs), write(' -> '),
	catch((read_term_from_atom(A, T, []), p(T)), error(syntax_error(E), _), (write(syntax_error(E)))), nl.

wq(Cs) :- atom_codes(A, Cs), write(Cs), write(' -> '), writeq(A), nl.

round_trip(Cs) :-
	atom_codes(A, Cs), format(atom(S), "~q", [f(A, -(A), A-A, [A])]), atom_concat(S, ' .', S1),
	(	catch(read_term_from_atom(S1, T, []), _, fail), T == f(A, -(A), A-A, [A]) -> true
	;	write(round_trip_failed(Cs)), nl
	).

types(C) :-
	char_code(Ch, C),
	findall(T, (member(T, [alpha, alnum, upper, lower, layout, decimal_digit, numeric, ascii_punctuation]), char_type(Ch, T)), Ts),
	write(C), write(' '), write(Ts), nl.

main :-
	Names = [0x661, 0xFF11, 0x300, 0x2160, 0x4E2D, 0x1C5, 0xC9, 0xE9, 0x2192, 0xD7, 0x200B],
	forall(member(C, Names), rd([0'f, 0'(, C, 0')])),
	forall(member(C, [0x661, 0x300, 0x2160]), rd([0'f, 0'(, 0'a, C, 0')])),
	forall(member(C, [0x661, 0x300]), rd([0'f, 0'(, C, 0'a, 0')])),
	Spaces = [0xA0, 0x1680, 0x2003, 0x202F, 0x3000, 0x85, 0x2028, 0x2029],
	forall(member(C, Spaces), rd([0'f, 0'(, C, 0'1, 0',, 0'a, C, 0')])),
	forall(member(C, [0x200B, 0xFEFF]), rd([0'f, 0'(, C, 0'1, 0')])),
	forall(member(C, [0xA0, 0x3000, 0x85]), (catch(number_codes(N, [C, 0'1]), _, N = error), write(number_codes(C, N)), nl)),
	forall(member(Cs, [[0x661], [0'a, 0x661], [0x661, 0'a], [0'a, 0x300], [0x300], [0x4E2D], [0x1C5, 0'a], [0x2160], [0xA0], [0x85], [0x2192], [0xD7]]), wq(Cs)),
	forall(member(Cs, [[0x661], [0'a, 0x661], [0x661, 0'a], [0'a, 0x300], [0x300], [0x300, 0'a], [0x4E2D], [0x4E2D, 0x661], [0x1C5], [0xE9],
		[0x2160], [0xA0], [0x85], [0x2028], [0x3000, 0'a], [0x2192], [0xD7], [0xD7, 0xD7], [0x200B], [0x1F600]]), round_trip(Cs)),
	write(round_trips_done), nl,
	forall(member(C, [0'7, 0'_, 0x661, 0xFF11, 0x300, 0x2160, 0x4E2D, 0x1C5, 0xC9, 0xE9, 0xA0, 0xA1, 0x85, 0x2028, 0x200B]), types(C)).
