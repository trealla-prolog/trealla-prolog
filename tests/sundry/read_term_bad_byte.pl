% A byte that is no character used to stop read_term/3 for good: the error left it unread, so every later read
% raised on it again. On a serial console one byte of line noise wedged the toplevel until the power was cut.

:- initialization(main).

main :-
	File = 'tmp_read_term_bad_byte.txt',
	forall(member(Case-Bytes, [
			start-[0xff, 0'\n, 0'f, 0'o, 0'o, 0'., 0'\n],
			after_end-[0'f, 0'o, 0'o, 0'., 0xff, 0'\n, 0'b, 0'a, 0'r, 0'., 0'\n],
			in_term-[0'x, 0'(, 0xff, 0'), 0'., 0' , 0'y, 0'., 0'\n],
			quoted-[0'\', 0'a, 0xff, 0'b, 0'\', 0'., 0' , 0'z, 0'., 0'\n],
			doubled_quote-[0'\', 0'i, 0't, 0'\', 0'\', 0's, 0xff, 0'\', 0'., 0' , 0'z, 0'., 0'\n],
			string-[0'", 0'a, 0xfe, 0'b, 0'", 0'., 0' , 0'z, 0'., 0'\n],
			two_bytes-[0xff, 0xfe, 0'\n, 0'o, 0'k, 0'., 0'\n]
		]), (
			write_bytes(File, Bytes),
			setup_call_cleanup(open(File, read, S), reads(S, 5, Rs), close(S)),
			format("~w: ~q~n", [Case, Rs])
		)),
	delete_file(File).

write_bytes(File, Bytes) :-
	setup_call_cleanup(open(File, write, S, [type(binary)]), maplist(put_byte(S), Bytes), close(S)).

% Up to N reads, each a term or the error it raised, stopping at the end of the file.
reads(_, 0, []) :- !.
reads(S, N, [R|Rs]) :-
	catch(read_term(S, T, []), error(E, _), true),
	(	nonvar(E) -> R = E ; R = T ),
	(	R == end_of_file
	->	Rs = []
	;	N1 is N-1,
		reads(S, N1, Rs)
	).
