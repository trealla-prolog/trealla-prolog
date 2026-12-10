% string_length/2, string_codes/2 and split_string/4 take a list of characters or codes as its text, as SWI-Prolog
% does; "ab" and [a,b] are one term here, so a packed tail is text too. string_length/2 counted UTF-8 bytes of a
% list, and gave the length of a partial list's prefix; string_codes/2 and split_string/4 refused any list.

:- initialization(main).

t(Label, Goal, Show) :-
	(   catch(Goal, E, true)
	->  (var(E) -> format("~w: ~q~n", [Label, Show]) ; E = error(F, _), format("~w: raised ~q~n", [Label, F]))
	;   format("~w: failed~n", [Label])
	).

main :-
	t(length_chars, string_length([é,b], N1), N1),
	t(length_codes, string_length([233,98], N2), N2),
	t(length_packed_tail, string_length([a|"bé"], N3), N3),
	t(length_partial, string_length([a|_], N4), N4),
	t(length_improper, string_length([a|foo], N5), N5),
	t(length_not_text, string_length([f(x)], N6), N6),
	t(length_string, string_length("éb", N7), N7),
	t(codes_chars, string_codes([é,b], C1), C1),
	t(codes_codes, string_codes([233,98], C2), C2),
	t(codes_packed_tail, string_codes([a|"bé"], C3), C3),
	t(codes_check, string_codes([é], [233]), yes),
	t(codes_partial_codes, string_codes([a,b], [97|T]), T),
	t(codes_partial, string_codes([a|_], C4), C4),
	t(codes_not_text, string_codes([f(x)], C5), C5),
	t(split_chars, split_string([a,',',b], ",", "", P1), P1),
	t(split_codes, split_string([97,44,98], ",", "", P2), P2),
	t(split_sep_list, split_string("a,b", [','], [], P3), P3),
	t(split_pad_list, split_string([' ',a,' '], "", [' '], P4), P4),
	t(split_utf8, split_string([é,',',b], [','], [' '], P5), P5),
	t(split_empty_fields, split_string("/a//b", [/], [], P6), P6),
	t(split_partial, split_string([a|_], ",", "", P7), P7),
	t(split_not_text, split_string("a", [f(x)], "", P8), P8),
	t(split_improper, split_string("a b", " ", [a|foo], P9), P9).
