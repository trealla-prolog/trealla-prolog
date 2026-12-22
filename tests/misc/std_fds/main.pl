% Driver for tests/misc/std_fds.sh: three files opened, text printed on both standard outputs, then the files written.
% The last file made says that the others are complete.

main(P) :-
	findall(S, (member(N, [1, 2, 3]), atomic_list_concat([P, N], F), open(F, write, S)), Ss),
	format("stray output~n", []),
	flush_output,
	format(user_error, "stray error~n", []),
	forall(member(S, Ss), (format(S, "data~n", []), close(S))),
	atomic_list_concat([P, done], D),
	open(D, write, SD),
	close(SD).
