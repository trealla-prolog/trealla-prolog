% SWI's string_chars/2, string_code/3, string_to_atom/2, number_string/2 and term_string/2,3. Text (a string or char
% list, the same thing here) prints as s/1 and atoms as a/1, so the output shows which comes back; errors print their formal term.

:- initialization(main).

show(X, s('')) :- X == [], !.
show(X, a(X)) :- atom(X), !.
show(X, X) :- number(X), !.
show(X, X) :- var(X), !.
show(X, s(A)) :- is_list(X), maplist(is_char, X), !, atom_chars(A, X).
show(X, X).

is_char(C) :- atom(C), atom_length(C, 1).

t(Label, Out, Goal) :-
	findall(Shown, (catch(Goal, error(E, _), (Shown = [E], true)), (var(Shown) -> maplist(show, Out, Shown) ; true)), L),
	write(Label), write(': '), writeq(L), nl.

main :-
	t(chars_out, [Cs], string_chars("ab", Cs)),
	t(chars_in, [S], string_chars(S, [a,b])),
	t(chars_in_codes, [S], string_chars(S, [0'a,0'b])),
	t(chars_check, [], string_chars("ab", [a,b])),
	t(chars_check_wrong, [], string_chars("ab", [a])),
	t(chars_atom, [Cs], string_chars(ab, Cs)),
	t(chars_number, [Cs], string_chars(12, Cs)),
	t(chars_empty, [Cs], string_chars("", Cs)),
	t(chars_empty_in, [S], string_chars(S, [])),
	t(chars_utf8, [Cs], string_chars("héé", Cs)),
	t(chars_inst, [], string_chars(_, _)),
	t(chars_partial, [], string_chars(_, [a|_])),
	t(chars_var_element, [], string_chars(_, [a,_])),
	t(chars_bad_element, [], string_chars(_, [a,f(x)])),
	t(chars_bad_text, [], string_chars(f(x), _)),
	t(chars_bad_tail, [], string_chars(_, [a|b])),
	t(chars_packed_codes, [Cs], (atom_codes(abc, L), string_chars(L, Cs))),
	t(chars_packed_codes_in, [S], (atom_codes(abc, L), string_chars(S, L))),
	t(code_first, [C], string_code(1, "abc", C)),
	t(code_last, [C], string_code(3, "abc", C)),
	t(code_past, [C], string_code(4, "abc", C)),
	t(code_zero, [C], string_code(0, "abc", C)),
	t(code_enum, [I, C], string_code(I, "abc", C)),
	t(code_atom, [C], string_code(1, abc, C)),
	t(code_utf8, [C], string_code(2, "héllo", C)),
	t(code_check, [], string_code(1, "abc", 0'a)),
	t(code_negative, [], string_code(-1, "abc", _)),
	t(code_not_integer, [], string_code(a, "abc", _)),
	t(code_inst, [], string_code(1, _, _)),
	t(code_number, [], string_code(1, 12, _)),
	t(code_packed_codes, [I, C], (atom_codes(ab, L), string_code(I, L, C))),
	t(to_atom, [A], string_to_atom("ab", A)),
	t(to_atom_in, [S], string_to_atom(S, ab)),
	t(to_atom_check, [], string_to_atom("ab", ab)),
	t(to_atom_number, [A], string_to_atom(12, A)),
	t(to_atom_number_in, [S], string_to_atom(S, 12)),
	t(to_atom_empty, [A], string_to_atom("", A)),
	t(to_atom_inst, [], string_to_atom(_, _)),
	t(number, [N], number_string(N, "42")),
	t(number_float, [N], number_string(N, "4.5e3")),
	t(number_hex, [N], number_string(N, "0x1F")),
	t(number_char, [N], number_string(N, "0'a")),
	t(number_plus, [N], number_string(N, "+3")),
	t(number_minus, [N], number_string(N, "-3")),
	t(number_minus_space, [N], number_string(N, "- 3")),
	t(number_leading_space, [N], number_string(N, " 42")),
	t(number_trailing_space, [N], number_string(N, "42 ")),
	t(number_not, [N], number_string(N, "abc")),
	t(number_trailing_junk, [N], number_string(N, "42abc")),
	t(number_empty, [N], number_string(N, "")),
	t(number_codes, [N], number_string(N, [0'4,0'2])),
	t(number_packed_codes, [N], (atom_codes('42', L), number_string(N, L))),
	t(number_from_number_codes, [N], (number_codes(-7, L), number_string(N, L))),
	t(number_from_format_codes, [N], (format(codes(L), "~w", [3.5]), number_string(N, L))),
	t(number_overflow, [N], number_string(N, "1.0e400")),
	t(number_out, [S], number_string(42, S)),
	t(number_out_float, [S], number_string(1.5, S)),
	t(number_check, [], number_string(42, "42")),
	t(number_check_float, [], number_string(42, "42.0")),
	t(number_inst, [], number_string(_, _)),
	t(number_atom, [], number_string(_, '42')),
	t(number_not_number, [], number_string(a, _)),
	t(term_out, [S], term_string(f(x, 'A b', "s", [1]), S)),
	t(term_out_ops, [S], term_string(1+2*3, S)),
	t(term_out_var, [S], (term_string(f(X, Y, X), S0), sub_string(S0, 0, 2, _, S), Y = Y)),
	t(term_out_unquoted, [S], term_string('A b', S, [quoted(false)])),
	t(term_in, [T], term_string(T, "f(a, [1,2])")),
	t(term_in_shared, [], (term_string(f(A1, B1, C1), "f(X,Y,X)"), A1 == C1, A1 \== B1)),
	t(term_in_names, [names(Ns)], (term_string(_, "g(A,B)", [variable_names(V)]), findall(N, member(N=_, V), Ns))),
	t(term_in_full_stop, [T], term_string(T, "x.")),
	t(term_in_empty, [T], term_string(T, "")),
	t(term_in_bad, [], term_string(_, "f(")),
	t(term_in_codes, [T], term_string(T, [0'f,0'(,0'x,0')])),
	t(term_in_chars, [T], term_string(T, [f,'(',x,')'])),
	t(term_in_packed_codes, [T], (atom_codes('g(1)', L), term_string(T, L))),
	t(term_in_number, [T], term_string(T, 42)),
	t(term_in_partial, [], term_string(_, [a|_])),
	t(term_round_trip, [], (term_string(g('X y', "s", 0'a, -1), S1), term_string(T1, S1), T1 == g('X y', "s", 0'a, -1))).
