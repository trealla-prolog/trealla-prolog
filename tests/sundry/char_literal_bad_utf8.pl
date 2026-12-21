% 0' followed by a byte that starts no UTF-8 character was decoded leniently and reported as syntax_error(read_term),
% where such a byte anywhere else in a read is representation_error(character) (issue #1099). Reading goes on after it.

:- initialization(main).

main :-
	F = 'tmp_char_literal_bad_utf8.pl',
	open(F, write, W, [type(binary)]),
	forall(member(Bs, [[0'x, 0'(, 0'0, 0''', 0xff, 0'), 0'., 10], [0'v, 0'(, 0'0, 0''', 0'a, 0'), 0'., 10],
			[0'y, 0'(, 0'a, 0xff, 0'b, 0'), 0'., 10]]),
		forall(member(B, Bs), put_byte(W, B))),
	close(W),
	open(F, read, S),
	forall(between(1, 4, _), (catch(read(S, T), error(E, _), T = err(E)), writeq(T), nl)),
	close(S),
	delete_file(F).
