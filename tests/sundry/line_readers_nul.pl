% The line readers took the line's length from strlen(), so a NUL in it ended the line and the rest was lost:
% read_line_to_codes gave [97,98] for "ab\0cd". As in SWI's read_line_to_codes/2, the whole line is read.

:- initialization(main).

main :-
	F = 'tmp_line_readers_nul.txt',
	open(F, write, W), format(W, "ab~ccd~nxy~n", [0]), close(W),
	open(F, read, S1), read_line_to_codes(S1, L1), read_line_to_codes(S1, L1b), close(S1), writeq(L1-L1b), nl,
	open(F, read, S2), read_line_to_string(S2, L2), close(S2), string_length(L2, N2), writeq(N2), nl,
	open(F, read, S3), getline(S3, L3), close(S3), length(L3, N3), writeq(N3), nl,
	open(F, read, S4), getlines(S4, L4), close(S4), maplist(length, L4, N4), writeq(N4), nl,
	open_string("pq\0\rs\ntu\n", S5), read_line_to_codes(S5, L5), close(S5), writeq(L5), nl,
	delete_file(F).
