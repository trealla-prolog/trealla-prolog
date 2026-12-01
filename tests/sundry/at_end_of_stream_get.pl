% at_end_of_stream/0,1 pushed the EOF it read back onto the stream, which hid the end from the next read:
% get_char/2 gave '' and peek_char/2 the same, before a second read found end_of_file.

:- initialization(main).

file(Name, Text) :- open(Name, write, S), write(S, Text), close(S).

t(Label, Goal, Out) :-
	(	catch(Goal, E, (Out = E))
	->	true
	;	Out = failed
	),
	writeq(Label-Out), nl.

main :-
	F = 'tmp_at_end_of_stream_get.txt',
	file(F, ''),
	open(F, read, S1), t(empty_get_char, (at_end_of_stream(S1), get_char(S1, C1)), C1), close(S1),
	open(F, read, S2), t(empty_peek_char, (at_end_of_stream(S2), peek_char(S2, C2)), C2), close(S2),
	open(F, read, S3), t(empty_get_code, (at_end_of_stream(S3), get_code(S3, C3)), C3), close(S3),
	open(F, read, S4), t(empty_twice, (at_end_of_stream(S4), at_end_of_stream(S4), get_char(S4, C4)), C4), close(S4),
	open(F, read, S5), current_input(Old),
	set_input(S5), t(empty_arity_0, (at_end_of_stream, get_char(C5)), C5), set_input(Old), close(S5),
	open(F, read, S6, [type(binary)]), t(empty_get_byte, (at_end_of_stream(S6), get_byte(S6, B6)), B6), close(S6),
	file(F, 'ab'),
	open(F, read, S7), t(not_at_end_keeps_char, (\+ at_end_of_stream(S7), get_char(S7, C7)), C7), close(S7),
	open(F, read, S8), t(after_last_char, (get_char(S8, _), get_char(S8, _), at_end_of_stream(S8), get_char(S8, C8)), C8), close(S8),
	open(F, read, S9, [eof_action(reset)]), t(reset, (get_char(S9, _), get_char(S9, _), at_end_of_stream(S9), get_char(S9, C9)), C9), close(S9),
	delete_file(F),
	halt.
