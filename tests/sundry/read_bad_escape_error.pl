% After a bad escape read/1 reports illegal_character_escape, where skipping the rest of the line read its closing quote
% as opening a quoted atom and reported unterminated_quoted_atom. What is skipped is unchanged, as UWN's conformity
% suite has it (tests/issues/test1099d.pl), and a non-character octet met there is still a representation error.

:- initialization(main).

text("'\\x110000\\'. lost1.\nnext1.\n\"\\q\". lost2.\nnext2.\n'\\u41'.\nnext3.\n'\\x\\'.\nnext4.\nX = 1(a). next5.\n'ok'.\n").

main :-
	text(T),
	open_string(T, S1), read_all(S1, L1), close(S1),
	writeq(string(L1)), nl,
	F = 'read_bad_escape_error.tmp',
	open(F, write, W), format(W, "~s", [T]), close(W),
	open(F, read, S2), read_all(S2, L2), close(S2),
	delete_file(F),
	(L1 == L2 -> writeq(file(same)) ; writeq(file(L2))), nl.

read_all(S, L) :-
	catch(read(S, X), error(E, _), X = err(E)),
	(X == end_of_file -> L = [] ; L = [X|L0], read_all(S, L0)).
