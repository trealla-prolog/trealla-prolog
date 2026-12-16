% read_term/3's line_counts(Start, End) at end of file: a bound Start or End that differs fails, as after a term.

:- initialization(main).

rd(Text, T, Opts) :-
	open_string(Text, S),
	call_cleanup(read_term(S, T, Opts), close(S)).

t(Name, G) :-
	catch((G -> R = yes ; R = no), error(E, _), R = error(E)),
	write(Name-R), nl.

main :-
	rd("", T1, [line_counts(A1, B1)]), write(eof(T1, A1, B1)), nl,
	rd("\n\n", T2, [line_counts(A2, B2)]), write(eof_after_lines(T2, A2, B2)), nl,
	rd("\n\nf(\nx). ", T3, [line_counts(A3, B3)]), write(term(T3, A3, B3)), nl,
	t(eof_start_wrong, rd("", _, [line_counts(5, _)])),
	t(eof_end_wrong, rd("", _, [line_counts(_, 5)])),
	t(eof_both_right, rd("", _, [line_counts(1, 1)])),
	t(eof_term_is_start, rd("", T4, [line_counts(T4, _)])),
	t(term_start_wrong, rd("a. ", _, [line_counts(5, _)])),
	t(term_both_right, rd("a. ", _, [line_counts(1, 1)])).
