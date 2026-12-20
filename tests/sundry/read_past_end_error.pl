% read/1,2 and read_term/2,3 kept returning end_of_file on a stream opened with eof_action(error);
% the next read past the end raises, as get_char/2 already did. Stream errors name the stream, not its index.

:- initialization(main).

file('read_past_end_error.tmp').

% t(Name, Mode, Options, Stream, Goal): Goal on a fresh stream, closed whatever happens.
t(Name, Mode, Opts, S, G) :-
	file(F),
	catch(setup_call_cleanup(open(F, Mode, S, Opts), (G -> R = yes ; R = no), close(S)), error(E, _), R = E),
	show(Name, R).

% The stream's number varies, so only its form is shown.
show(Name, permission_error(A, B, S)) :- !,
	format(atom(Q), "~q", [S]),
	( sub_atom(Q, 0, _, _, '\'$stream\'(') -> F = stream_term ; F = Q ),
	writeq(Name-permission_error(A, B, F)), nl.
show(Name, R) :- writeq(Name-R), nl.

as_input(S, G) :- current_input(I), setup_call_cleanup(set_input(S), G, set_input(I)).

main :-
	file(F),
	open(F, write, W), write(W, 'x.\n'), close(W),
	t(read2, read, [eof_action(error)], S1, (read(S1, X1), read(S1, Y1), writeq(X1-Y1), nl, read(S1, _))),
	t(read_term3, read, [eof_action(error)], S2, (read_term(S2, _, []), read_term(S2, Y2, []), writeq(Y2), nl, read_term(S2, _, []))),
	t(read1, read, [eof_action(error)], S3, as_input(S3, (read(_), read(_), read(_)))),
	t(read_term2, read, [eof_action(error)], S4, as_input(S4, (read_term(_, []), read_term(_, []), read_term(_, [])))),
	t(eof_code, read, [eof_action(eof_code)], S5, (read(S5, _), read(S5, A5), read(S5, B5), writeq(A5-B5), nl)),
	t(get_char_past, read, [eof_action(error)], S6, (get_char(S6, _), get_char(S6, _), get_char(S6, _), get_char(S6, C6), writeq(C6), nl, get_char(S6, _))),
	t(binary_get_char, read, [type(binary)], S7, get_char(S7, _)),
	t(text_get_byte, read, [], S8, get_byte(S8, _)),
	t(binary_write, append, [type(binary)], S9, write(S9, a)),
	t(text_put_byte, append, [], S10, put_byte(S10, 65)),
	delete_file(F).
