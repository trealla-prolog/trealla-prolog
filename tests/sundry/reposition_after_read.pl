% set_stream_position/2 kept the rest of the line read/1 had taken off the stream, so get_char/2, peek_char/2 and
% read_line_to_string/2 read on from that and not from the new position, and kept end_of_stream(past).

:- initialization(main).

open_it(S) :- open('tmp_reposition_after_read.txt', read, S, [reposition(true)]).

main :-
	open('tmp_reposition_after_read.txt', write, W), write(W, 'abc.\ndef.\n'), close(W),
	open_it(S1), stream_property(S1, position(P1)), read(S1, T1), writeq(T1), nl,
	set_stream_position(S1, P1), get_char(S1, C1), writeq(C1), nl, read(S1, U1), writeq(U1), nl, close(S1),
	open_it(S2), get_char(S2, _), stream_property(S2, position(P2)), read(S2, T2), writeq(T2), nl,
	set_stream_position(S2, P2), get_char(S2, C2), writeq(C2), nl, close(S2),
	open_it(S3), stream_property(S3, position(P3)), read(S3, _), read(S3, _), read(S3, E3), writeq(E3), nl,
	set_stream_position(S3, P3), stream_property(S3, end_of_stream(ES)), writeq(ES), nl,
	get_char(S3, C3), writeq(C3), nl, close(S3),
	open_it(S4), stream_property(S4, position(P4)), read(S4, _),
	set_stream_position(S4, P4), peek_char(S4, C4), writeq(C4), nl, read_line_to_string(S4, L4), writeq(L4), nl, close(S4),
	delete_file('tmp_reposition_after_read.txt').
