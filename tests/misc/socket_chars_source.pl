% '$client'/5 and '$server'/3 copied a source given as a chars list as if an atom, so the socket's file_name and
% alias were '.', its functor's name. They are the list's text, as for an atom.

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten])
	->	forall(member(N, [client_file, client_alias, server_file]), (writeq(N-ok), nl))	% no sockets there
	;	run
	).

run :-
	'$server'(Port, SS, []),
	format(atom(A), "127.0.0.1:~d", [Port]), atom_chars(A, [C1|Cs]),
	'$client'([C1|Cs], _, _, C, []),				% a list cell before the packed rest: not an atom
	stream_property(C, file_name(CF)), check(client_file, CF == A),
	check(client_alias, stream_property(C, alias(A))),
	close(C), close(SS),
	atom_chars('127.0.0.1:0', [D1|Ds]),
	'$server'([D1|Ds], SS2, []),
	stream_property(SS2, file_name(SF)), check(server_file, SF == '127.0.0.1:0'),
	close(SS2).

check(N, G) :- (call(G) -> R = ok ; R = failed), writeq(N-R), nl.
