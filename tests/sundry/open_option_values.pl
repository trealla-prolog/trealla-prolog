% open/4 ignored an eof_action, reposition or bom value it didn't know, so eof_action(foo) opened the stream with
% the default. As in Scryer and GNU, and as type/1 already did, it is domain_error(stream_option, Option).

:- initialization(main).

main :-
	F = 'tmp_open_option_values.txt',
	open(F, write, W), write(W, x), close(W),
	forall(member(O, [eof_action(foo), reposition(foo), bom(foo), type(foo), eof_action(error), eof_action(eof_code), eof_action(reset), reposition(true), bom(false)]),
		(catch((open(F, read, S, [O]), close(S), R = ok), error(E, _), R = E), writeq(O-R), nl)),
	delete_file(F).
