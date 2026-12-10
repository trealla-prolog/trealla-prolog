% read_string/3 and read_string/5, as SWI-Prolog has them: a count of characters, or all to the end, counted;
% and a field to the first of some separators, padding skipped before and dropped after, Sep -1 at the end.
% The characters come as get_char/2 would take them: one put back first, then what read/1 had read of the line.
% stream_property(S, line_count(N)) crashed on a stream not yet read, which had no parser to count in.

:- initialization(main).

text(F, T) :- open(F, write, W), write(W, T), close(W).
bytes(F, Bs) :- open(F, write, W, [type(binary)]), maplist(put_byte(W), Bs), close(W).

a(S, A) :- atom_chars(A, S).

fields(S, Seps, Pads, Fs) :-
	read_string(S, Seps, Pads, Sep, Str), a(Str, A),
	( Sep == -1 -> Fs = [Sep-A] ; Fs = [Sep-A|T], fields(S, Seps, Pads, T) ).

t(Label, Goal, Out) :-
	(	catch(Goal, error(E, _), Out = E)
	->	true
	;	Out = failed
	),
	writeq(Label-Out), nl.

main :-
	F = 'tmp_read_string.txt',
	text(F, 'héllo wörld\nline two\n'),
	t(count_then_rest, (open(F, read, S1), read_string(S1, 5, X1), read_string(S1, N1, Y1), close(S1), a(X1, A1), a(Y1, B1)), A1-N1-B1),
	t(zero_reads_nothing, (open(F, read, S2), read_string(S2, 0, X2), read_string(S2, 1, Y2), close(S2), a(Y2, B2)), X2-B2),
	t(past_the_end, (open(F, read, S3), read_string(S3, _, _), read_string(S3, 3, X3), read_string(S3, N3, Y3), close(S3)), X3-N3-Y3),
	t(empty_is_empty_string, (open(F, read, S4), read_string(S4, 0, X4), close(S4), X4 == ""), true),
	t(unified_after_reading, (open(F, read, S5), ( read_string(S5, 3, "hé") -> R5 = no ; read_string(S5, 2, X5), a(X5, R5) ), close(S5)), R5),
	t(count_past_the_end, (open(F, read, S6), read_string(S6, 100, X6), close(S6), string_length(X6, L6)), L6),
	t(big_count, (open(F, read, S7), read_string(S7, 100000000000000000000, X7), close(S7), string_length(X7, L7)), L7),
	text(F, '  a b , c\n\nd'),
	t(fields, (open(F, read, S8), fields(S8, "\n,", " ", L8), close(S8)), L8),
	t(fields_as_codes, (open(F, read, S9), fields(S9, [0'\n, 0',], [0' ], L9), close(S9)), L9),
	t(fields_as_chars, (open(F, read, S10), fields(S10, ['\n', ','], [' '], L10), close(S10)), L10),
	t(fields_as_atoms, (open(F, read, S11), fields(S11, '\n,', ' ', L11), close(S11)), L11),
	t(no_separators_reads_all, (open(F, read, S12), fields(S12, "", "", L12), close(S12)), L12),
	text(F, 'x\n\n  y\n'),
	t(padding_skips_blank_lines, (open(F, read, S13), fields(S13, "\n", "\n ", L13), close(S13)), L13),
	t(unread_line_count, (open(F, read, S14), stream_property(S14, line_count(C14)), close(S14)), C14),
	text(F, 'foo(1). rest\nnext\n'),
	t(lines_counted, (open(F, read, S23), read(S23, _), stream_property(S23, line_count(C23)), read_string(S23, "\n", "", _, _), stream_property(S23, line_count(C23a)), read_string(S23, _, _), stream_property(S23, line_count(C23b)), close(S23)), C23/C23a/C23b),
	t(after_read, (open(F, read, S15), read(S15, T15), read_string(S15, N15, X15), close(S15), a(X15, A15)), T15-N15-A15),
	t(field_after_read, (open(F, read, S16), read(S16, _), fields(S16, "\n", " ", L16), close(S16)), L16),
	t(after_peek, (open(F, read, S17), peek_char(S17, P17), read_string(S17, 3, X17), close(S17), a(X17, A17)), P17-A17),
	t(after_unget, (open(F, read, S18), get_char(S18, _), unget_char(S18, z), read_string(S18, 3, X18), close(S18), a(X18, A18)), A18),
	t(string_stream, (open_string("a b,c", S19), fields(S19, ",", " ", L19)), L19),
	bytes(F, [195,169,33]),
	t(binary_octets, (open(F, read, S20, [type(binary)]), read_string(S20, N20, X20), close(S20), maplist(char_code, X20, C20)), N20-C20),
	t(text_utf8, (open(F, read, S21), read_string(S21, N21, X21), close(S21), maplist(char_code, X21, C21)), N21-C21),
	bytes(F, [97,255,98,0,99]),
	t(ill_formed_and_nul, (open(F, read, S22), read_string(S22, N22, X22), close(S22), maplist(char_code, X22, C22)), N22-C22),
	t(stream_unbound, read_string(_, 3, _), _),
	t(length_not_integer, read_string(user_input, foo, _), _),
	t(length_negative, read_string(user_input, -1, _), _),
	t(output_stream, read_string(user_output, 3, _), _),
	t(separators_unbound, read_string(user_input, _, "", _, _), _),
	t(separators_partial, read_string(user_input, [a|_], "", _, _), _),
	t(separators_not_text, read_string(user_input, foo(x), "", _, _), _),
	t(padding_not_text, read_string(user_input, "", 1.5, _, _), _),
	delete_file(F),
	halt.
