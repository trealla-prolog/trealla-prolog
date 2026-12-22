% An engine handle is a stream slot with no mode or file, and the stream builtins took it: write/2, read/2, nl/1 and
% the rest crashed in strcmp on its mode. Now, as in SWI, it is no stream to them; the engine builtins, close/1 and
% stream_property/2 still find it, and those that list engines give the handle engine_create/3 did.

:- initialization(main).

main :-
	engine_create(X, member(X, [1, 2]), E),
	forall(member(G, [write(E, x), nl(E), read(E, _), get_char(E, _), put_char(E, a), flush_output(E),
			format(E, "x", []), peek_char(E, _), put_byte(E, 1), tab(E, 2), at_end_of_stream(E),
			set_input(E), set_output(E), write_term(E, x, []), read_term(E, _, [])]),
		(	catch((G -> R = yes ; R = no), error(Er, _), R = Er),
			functor(G, N, A),
			(R = existence_error(stream, E) -> R2 = existence_error ; R2 = R),
			writeq(N/A-R2), nl
		)),
	(is_stream(E) -> writeln(is_stream) ; writeln(not_is_stream)),
	engine_next(E, Y), writeq(Y), nl,
	(is_engine(E) -> writeln(is_engine) ; true),
	(current_engine(E) -> writeln(current_engine) ; true),
	stream_property(E, end_of_stream(EOS)), writeq(EOS), nl,
	format(atom(A), "~q", [E]),
	forall((current_engine(E1) ; stream_property(E1, engine(true)) ; stream_property(E1, _), is_engine(E1)),
		(format(atom(A1), "~q", [E1]), (A1 == A -> writeln(same_handle) ; writeq(A1), nl))),
	engine_destroy(E),
	(is_engine(E) -> true ; writeln(destroyed)).
