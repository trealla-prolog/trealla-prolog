% Leading hyphen in the first character class read uninitialized ccl_buf[0], and a trailing backslash left an uninitialized regex_t slot.
% Without the fix the backslash checks always fail, the hyphen ones only when that heap byte happens to be nonzero.

:- initialization(main).

t(Label, Got, Expected) :-
	(	Got == Expected -> write(ok) ; write(got(Got)) ),
	write(' '), write(Label), nl.

main :-
	sre_match("[-a]", "-", M1, R1), t(class_leading_dash, M1-R1, "-"-[]),
	sre_match("[-a]", "b-a", M2, R2), t(class_leading_dash_mid, M2-R2, "-"-"a"),
	sre_match("[^-a]", "-x", M3, R3), t(inv_class_leading_dash, M3-R3, "x"-[]),
	sre_match("[a-]", "-", M4, R4), t(class_trailing_dash, M4-R4, "-"-[]),
	sre_match("[-]", "-", M5, R5), t(class_only_dash, M5-R5, "-"-[]),
	( sre_compile("\\", _) -> C1 = compiled ; C1 = rejected ), t(trailing_bs_compile, C1, rejected),
	( sre_compile("a\\", _) -> C2 = compiled ; C2 = rejected ), t(trailing_bs_after_char, C2, rejected),
	sre_match("\\", "a", M6, R6), t(trailing_bs_match, M6-R6, []-[]),
	sre_match("a\\", "a", M7, R7), t(trailing_bs_after_char_match, M7-R7, []-[]),
	sre_match("\\\\", "a\\b", M8, R8), t(escaped_bs_match, M8-R8, "\\"-"b").
