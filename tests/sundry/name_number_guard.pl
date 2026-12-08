% name/2 and atom_number/2 try number_codes/2 only on text that could be a number: starting with a digit, a minus,
% a comment, layout or a non-ASCII character (number_codes/2 skips Unicode's White_Space). Results must stay as
% they were when they tried every text and caught the syntax error.

:- initialization(main).
:- set_prolog_flag(double_quotes, codes).

t(Cs) :-
	atom_codes(A, Cs),
	(	catch(name(X, Cs), error(E, _), X = E) -> true ; X = failed ),
	(	number(X) -> T = number ; atom(X) -> T = atom ; T = other ),
	(	catch(atom_number(A, N), error(E2, _), N = E2) -> true ; N = failed ),
	format("~q ~q ~w ~q~n", [A, X, T, N]).

main :-
	maplist(t, ["1", "007", "1.5", "1.0e3", "1e3", "1_000", "1 000", "0'a", "0x1F", "0b101", "0o17",
		"-1", "-0x1F", "- 1", "-", "-a", "-/**/1", "+1", "+",
		"/**/1", "/**/ -2", "/*x", "/", "//", "%c\n1", "%",
		" 1", "\t1", " 1 ", " a", "\xa0\1", "\x2003\1", "\x3000\1", "\x85\1", "\x200b\1", "\xfeff\1",
		"a", "a1", "1a", "inf", "nan", "'1'", "(1)", "-(1)", "[]", "\x2212\1", "\x661\", "\xff11\", "1.0e400", ""]),
	name(Y, [0'4, 0'2]), writeq(Y), nl,
	name(Z, [f, o, o]), writeq(Z), nl,
	(	atom_number(A, 42) -> writeq(A) ; write(failed) ), nl,
	(	atom_number(foo, 42) -> write(yes) ; write(failed) ), nl.
