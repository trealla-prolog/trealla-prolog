% format/3 and with_output_to/2 sinks as SWI takes them: atom/1, string/1, chars/1, codes/1 and the difference lists
% chars/2 and codes/2. A bound argument is compared, a variable sink is an instantiation error, anything else a type error.

:- initialization(main).

t(Label, Goal) :-
	catch((Goal -> R = Goal ; R = failed), error(E, _), R = E),
	write(Label), write(': '), writeq(R), nl.

main :-
	t(format_codes, format(codes(_), "ab", [])),
	t(format_codes_empty, format(codes(_), "", [])),
	t(format_codes_utf8, format(codes(_), "hé~w", [1])),
	t(format_chars_tail, format(chars(_, [x]), "ab", [])),
	t(format_codes_tail, format(codes(_, [0'x]), "ab", [])),
	t(format_codes_tail_var, format(codes(_, _), "ab", [])),
	t(format_chars_tail_empty, format(chars(_, [x]), "", [])),
	t(format_chars_tail_utf8, format(chars(_, []), "héé", [])),
	t(format_tail_bound_later, (format(chars(C1, T1), "ab", []), T1 = [c], C1 == [a,b,c])),
	t(format_tail_partial, (format(chars([a|X2], T2), "ab", []), X2 == [b|T2])),
	t(format_tail_after_long_arg, format(chars([a,b|_], [d]), "abc", [])),
	t(format_tail_mismatch, format(chars([b|_], _), "ab", [])),
	t(format_tail_shares, (Y3 = f(Z3), format(codes(C3, [Y3]), "a", []), Z3 = 1, C3 == [0'a, f(1)])),
	t(format_atom_bound, format(atom(ab), "ab", [])),
	t(format_atom_bound_wrong, format(atom(x), "ab", [])),
	t(format_atom_bound_alias, (A4 = x, format(atom(A4), "ab", []))),
	t(format_string_bound, format(string("ab"), "ab", [])),
	t(format_chars_bound, format(chars([a,b]), "ab", [])),
	t(format_codes_bound, format(codes([0'a,0'b]), "ab", [])),
	t(format_codes_bound_wrong, format(codes([0'a]), "ab", [])),
	t(format_var_sink, format(_, "ab", [])),
	t(format_bad_sink, format(foo(_), "ab", [])),
	t(format_bad_arity, format(codes(_, _, _), "ab", [])),
	t(format_bad_atom_arity, format(atom(_, _), "ab", [])),
	t(wot_chars_tail, with_output_to(chars(_, [x]), write(ab))),
	t(wot_codes_tail, with_output_to(codes(_, [0'x]), write(ab))),
	t(wot_codes_tail_var, with_output_to(codes(_, _), write(ab))),
	t(wot_tail_empty, with_output_to(chars(_, [x]), true)),
	t(wot_tail_goal_fails, with_output_to(chars(_, _), fail)),
	t(wot_chars_goal_fails, with_output_to(chars(_), fail)),
	t(wot_atom_bound, with_output_to(atom(ab), write(ab))),
	t(wot_atom_bound_wrong, with_output_to(atom(x), write(ab))),
	t(wot_chars_bound, with_output_to(chars([a,b]), write(ab))),
	t(wot_string_bound_wrong, with_output_to(string("x"), write(ab))),
	t(wot_codes, with_output_to(codes(_), write(ab))),
	t(wot_var_sink, with_output_to(_, write(ab))),
	t(wot_bad_sink, with_output_to(foo(_), write(ab))),
	t(wot_bad_arity, with_output_to(codes(_, _, _), write(ab))),
	t(wot_once, (with_output_to(chars(C5), member(X5, [a,b])), X5 == a, C5 == [])),
	t(wot_error, catch(with_output_to(chars(_), (write(x), throw(oops))), oops, true)).
