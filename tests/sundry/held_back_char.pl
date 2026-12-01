% A character read ahead by a peek, unget_char/1, at_end_of_stream/1 or stream_property/2 is held back as the
% stream's next. 0 meant none held, so a NUL was lost; read/1 and the line readers read past one, so the first
% character of a file went missing and the stale one kept at_end_of_stream/1 from seeing the end; a peek into
% the parser's line was read twice; and the properties held back a text stream's first byte, not its character.
% get_n_chars/3 dropped one put back at the end of the file, taking the end already reached for its own.

:- initialization(main).
:- use_module(library(charsio)).

bytes(F, Bs) :- open(F, write, W, [type(binary)]), maplist(put_byte(W), Bs), close(W).
text(F, T) :- open(F, write, W), write(W, T), close(W).

all_bytes(S, L) :- get_byte(S, B), ( B == -1 -> L = [] ; L = [B|T], all_bytes(S, T) ).
chars(S, 0, []) :- !.
chars(S, N, [C|Cs]) :- get_char(S, C), N1 is N-1, chars(S, N1, Cs).

aeos(S) :- ( at_end_of_stream(S) -> true ; true ).

terms(S, Xs) :- ( at_end_of_stream(S) -> Xs = [] ; read(S, X), Xs = [X|T], terms(S, T) ).
lines(S, P, Ls) :- ( at_end_of_stream(S) -> Ls = [] ; call(P, S, L), Ls = [L|T], lines(S, P, T) ).
rls(S, Cs) :- read_line_to_string(S, L), string_codes(L, Cs).
rlc(S, Cs) :- read_line_to_codes(S, Cs).
gl(S, Cs) :- getline(S, L), string_codes(L, Cs).

t(Label, Goal, Out) :-
	(	catch(Goal, error(E, _), Out = E)
	->	true
	;	Out = failed
	),
	writeq(Label-Out), nl.

main :-
	F = 'tmp_held_back_char.txt',
	bytes(F, [0,7]),
	t(peek_byte_nul, (open(F, read, S1, [type(binary)]), peek_byte(S1, P1), all_bytes(S1, L1), close(S1)), P1-L1),
	t(aeos_byte_nul, (open(F, read, S2, [type(binary)]), aeos(S2), all_bytes(S2, L2), close(S2)), L2),
	t(peek_char_nul, (open(F, read, S3), peek_char(S3, P3), get_char(S3, G3), close(S3), atom_codes(P3, C3), atom_codes(G3, D3)), C3-D3),
	t(unget_code_nul, (open(F, read, S4), get_char(S4, _), unget_code(S4, 0), get_code(S4, G4), close(S4)), G4),
	bytes(F, [195,169,33]),
	t(aeos_binary_multibyte, (open(F, read, S5, [type(binary)]), aeos(S5), all_bytes(S5, L5), close(S5)), L5),
	t(end_of_stream_text, (open(F, read, S6), stream_property(S6, end_of_stream(E6)), chars(S6, 2, L6), close(S6)), E6-L6),
	t(properties_text, (open(F, read, S7), findall(P, stream_property(S7, P), _), get_char(S7, G7), close(S7)), G7),
	text(F, 'abc.\ndef. ghi.\n'),
	t(peek_then_read, (open(F, read, S8), peek_char(S8, _), read(S8, X8), close(S8)), X8),
	t(unget_then_read, (open(F, read, S9), get_char(S9, _), unget_char(S9, z), read(S9, X9), close(S9)), X9),
	t(aeos_then_read, (open(F, read, S10), aeos(S10), read(S10, X10), close(S10)), X10),
	t(end_of_stream_then_read, (open(F, read, S11), stream_property(S11, end_of_stream(_)), read(S11, X11), close(S11)), X11),
	t(read_loop, (open(F, read, S12), terms(S12, X12), close(S12)), X12),
	t(read_peek_no_double, (open(F, read, S13), read(S13, _), read(S13, _), peek_char(S13, P13), chars(S13, 3, L13), close(S13)), P13-L13),
	t(unget_code_end_restores_nothing, (open(F, read, S14), get_char(S14, _), unget_code(S14, -1), get_char(S14, G14), close(S14)), G14),
	text(F, 'one\ntwo\n'),
	t(line_loop_string, (open(F, read, S15), lines(S15, rls, L15), close(S15), maplist(atom_codes, A15, L15)), A15),
	t(line_loop_codes, (open(F, read, S16), lines(S16, rlc, L16), close(S16), maplist(atom_codes, A16, L16)), A16),
	t(line_loop_getline, (open(F, read, S17), lines(S17, gl, L17), close(S17), maplist(atom_codes, A17, L17)), A17),
	t(peek_then_line, (open(F, read, S18), peek_char(S18, _), rls(S18, C18), close(S18), atom_codes(A18, C18)), A18),
	text(F, 'ab'),
	t(get_n_chars_all_unget_at_end, (open(F, read, S19), chars(S19, 3, _), unget_char(S19, z), get_n_chars(S19, N19, L19), close(S19), atom_chars(A19, L19)), N19-A19),
	t(get_n_chars_count_unget_at_end, (open(F, read, S20), chars(S20, 3, _), unget_char(S20, z), get_n_chars(S20, 2, L20), close(S20), atom_chars(A20, L20)), A20),
	t(get_n_chars_unget_midway, (open(F, read, S21), get_char(S21, _), unget_char(S21, y), get_n_chars(S21, N21, L21), close(S21), atom_chars(A21, L21)), N21-A21),
	delete_file(F),
	halt.
