% The line readers and get_n_chars/3 went on from the stream after read/1, and lost what it had read of the line:
% read(S, T), read_line_to_string(S, L) gave the next line. An empty line or string came back as '', not "",
% which is [], so read_line_to_string(S, "") failed on an empty line. And a binary stream's octets, read into a
% string, were octets only to a list walk: string_codes/2 and the rest decoded them as UTF-8. Answers as SWI-Prolog
% and Scryer give, but sub_string/5 of an atom, which stays an atom here.

:- initialization(main).
:- use_module(library(charsio)).

text(F, T) :- open(F, write, W), write(W, T), close(W).
bytes(F, Bs) :- open(F, write, W, [type(binary)]), maplist(put_byte(W), Bs), close(W).

% "" is [], so writeq/1 cannot tell it from the atom []: show it as "".

s(X, '""') :- X == [], !.
s(X, A) :- is_list(X), !, atom_chars(A, X).
s(X, X).

lines(S, R, Ls) :- call(R, S, L), ( L == end_of_file -> Ls = [] ; s(L, A), Ls = [A|T], lines(S, R, T) ).
rls(S, L) :- read_line_to_string(S, L).
rlc(S, L) :- read_line_to_codes(S, C), ( C == end_of_file -> L = C ; C == [] -> L = [] ; atom_codes(L, C) ).
gl(S, L) :- ( getline(S, L0) -> L = L0 ; L = end_of_file ).

t(Label, Goal, Out) :-
	(	catch(Goal, error(E, _), Out = E)
	->	true
	;	Out = failed
	),
	writeq(Label-Out), nl.

main :-
	F = 'tmp_line_after_read.txt',
	text(F, 'foo(1). rest\n\nlast.\n'),
	t(read_line_to_string, (open(F, read, S1), read(S1, T1), lines(S1, rls, L1), close(S1)), T1-L1),
	t(read_line_to_codes, (open(F, read, S2), read(S2, _), lines(S2, rlc, L2), close(S2)), L2),
	t(getline_2, (open(F, read, S3), read(S3, _), lines(S3, gl, L3), close(S3)), L3),
	t(getline_3, (open(F, read, S4), read(S4, _), getline(S4, X4, []), close(S4), s(X4, A4)), A4),
	t(getlines_2, (open(F, read, S5), read(S5, _), getlines(S5, X5), close(S5), maplist(s, X5, A5)), A5),
	t(get_line_to_chars, (open(F, read, S6), read(S6, _), get_line_to_chars(S6, X6, []), close(S6), atom_chars(A6, X6)), A6),
	t(get_n_chars_count, (open(F, read, S7), read(S7, _), get_n_chars(S7, 4, X7), close(S7), atom_chars(A7, X7)), A7),
	t(get_n_chars_all, (open(F, read, S8), read(S8, _), get_n_chars(S8, N8, X8), close(S8), atom_chars(A8, X8)), N8-A8),
	t(peek_then_line, (open(F, read, S9), read(S9, _), peek_char(S9, P9), read_line_to_string(S9, X9), close(S9), s(X9, A9)), P9-A9),
	t(unget_then_line, (open(F, read, S10), read(S10, _), get_char(S10, _), unget_char(S10, z), read_line_to_string(S10, X10), close(S10), s(X10, A10)), A10),
	t(newline_held_back, (open(F, read, S11), read(S11, _), read_line_to_string(S11, _), peek_char(S11, P11), read_line_to_string(S11, X11), read_line_to_string(S11, Y11), close(S11), s(X11, A11), s(Y11, B11)), P11-A11-B11),
	t(then_read_again, (open(F, read, S12), read(S12, _), read_line_to_string(S12, _), read_line_to_string(S12, _), read(S12, T12), close(S12)), T12),
	t(empty_line_is_empty_string, (open(F, read, S13), read_line_to_string(S13, _), read_line_to_string(S13, ""), close(S13)), true),
	t(get_n_chars_at_end, (open(F, read, S14), get_n_chars(S14, _, _), get_n_chars(S14, 3, X14), close(S14), s(X14, A14)), A14),
	t(split_string_empty, (split_string("", "", "", L15), maplist(s, L15, A15)), A15),
	t(split_string_empty_fields, (split_string(",", ",", "", L16), maplist(s, L16, A16)), A16),
	t(sub_string_empty, (sub_string("abc", 1, 0, _, X17), s(X17, A17)), A17),
	t(sub_string_empty_of_atom, sub_string(abc, 1, 0, _, X18), X18),
	t(sub_string_finds_empty, findall(B19, sub_string("ab", B19, 0, _, ""), L19), L19),
	t(string_codes_none, (string_codes(X20, []), s(X20, A20)), A20),
	t(string_codes_empty_atom, string_codes('', []), true),
	bytes(F, [195,169,33]),
	t(binary_read_string, (open(F, read, S21, [type(binary)]), read_string(S21, N21, X21), close(S21), string_codes(X21, C21), string_length(X21, L21)), N21-C21-L21),
	t(binary_get_n_chars, (open(F, read, S22, [type(binary)]), get_n_chars(S22, _, X22), close(S22), string_codes(X22, C22), sub_string(X22, 0, 1, _, Y22), string_codes(Y22, D22)), C22-D22),
	delete_file(F),
	halt.
