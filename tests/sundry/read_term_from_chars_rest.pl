% read_term_from_chars_/3,4 leave in Rest what follows the term read: it was found by searching for its text, which
% could find it earlier ("a. a." left all of it), and a Rest given bound was not compared.

:- initialization(main).

t(Name, G) :-
	catch((G -> R = yes ; R = no), error(E, _), R = error(E)),
	write(Name-R), nl.

main :-
	t(repeat_string, (read_term_from_chars_(T1, "a. a.", R1), T1 == a, R1 == "a.")),
	t(repeat_later, (read_term_from_chars_(T2, "foo. bar. foo.", R2), T2 == foo, R2 == "bar. foo.")),
	t(repeat_chars, (read_term_from_chars_(T3, [x,'.',' ',x,'.'], R3), T3 == x, R3 == [x,'.'])),
	t(repeat_utf8, (read_term_from_chars_(T4, "é. é.", R4), T4 == é, R4 == "é.")),
	t(repeat_opts, (read_term_from_chars_(T5, [variable_names(N5)], "f(X). f(X).", R5),
		T5 = f(A5), N5 == ['X'=A5], R5 == "f(X).")),
	t(last_term, (read_term_from_chars_(T6, "a.", R6), T6 == a, R6 == [])),
	t(bound_rest_right, read_term_from_chars_(x, "x. y.", "y.")),
	t(bound_rest_wrong, read_term_from_chars_(_, "x. y.", "zzz")),
	t(rest_is_term, read_term_from_chars_(T7, "a. b.", T7)).
