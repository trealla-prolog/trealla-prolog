% After read/1 the rest of its line is in the parser's buffer, which the character readers took as a C string:
% a NUL ended it, and the rest of the line, already taken from the stream, was lost. They go by its length now.
% And at_end_of_stream/1 took the FILE's end for the stream's when a last line with no newline was still unread.

:- initialization(main).

bytes(F, Bs) :- open(F, write, W, [type(binary)]), maplist(put_byte(W), Bs), close(W).

codes(S, 0, []) :- !.
codes(S, N, [C|Cs]) :- get_code(S, C), N1 is N-1, codes(S, N1, Cs).

aeos(S, A) :- ( at_end_of_stream(S) -> A = at ; A = not ).

t(Label, Goal, Out) :-
	(	catch(Goal, error(E, _), Out = E)
	->	true
	;	Out = failed
	),
	writeq(Label-Out), nl.

main :-
	F = 'tmp_nul_after_read.txt',
	atom_codes('foo. a', Pre), append(Pre, [0,0'b,0'\n], Line), bytes(F, Line),
	t(get_code, (open(F, read, S1), read(S1, X1), codes(S1, 5, L1), close(S1)), X1-L1),
	t(get_char, (open(F, read, S2), read(S2, _), get_char(S2, _), get_char(S2, _), get_char(S2, C2), get_char(S2, D2), close(S2), atom_codes(C2, E2)), E2-D2),
	t(peek_code, (open(F, read, S3), read(S3, _), codes(S3, 2, _), peek_code(S3, P3), codes(S3, 3, L3), close(S3)), P3-L3),
	t(peek_char, (open(F, read, S4), read(S4, _), codes(S4, 2, _), peek_char(S4, P4), get_char(S4, G4), close(S4), atom_codes(P4, Q4), atom_codes(G4, H4)), Q4-H4),
	t(at_end_of_stream, (open(F, read, S5), read(S5, _), codes(S5, 2, _), aeos(S5, A5), codes(S5, 3, L5), close(S5)), A5-L5),
	t(unget_then_codes, (open(F, read, S6), read(S6, _), get_char(S6, C6), unget_char(S6, C6), codes(S6, 5, L6), close(S6)), L6),
	t(end_of_stream_property, (open(F, read, S7), read(S7, _), codes(S7, 2, _), stream_property(S7, end_of_stream(E7)), codes(S7, 3, L7), close(S7)), E7-L7),
	atom_codes('foo. ', Pre2), append(Pre2, [0], Line2), bytes(F, Line2),
	t(trailing_nul, (open(F, read, S8), read(S8, _), get_char(S8, _), aeos(S8, A8), get_code(S8, C8), aeos(S8, B8), close(S8)), [A8,C8,B8]),
	atom_codes('foo. x', Line3), bytes(F, Line3),
	t(no_final_newline, (open(F, read, S9), read(S9, _), aeos(S9, A9), get_char(S9, C9), get_char(S9, D9), aeos(S9, B9), close(S9)), [A9,C9,D9,B9]),
	delete_file(F),
	halt.
