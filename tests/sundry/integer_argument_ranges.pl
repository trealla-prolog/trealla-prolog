% An integer argument past what its builtin can hold is refused: a bigint was read as its pointer and a small integer
% was cut to a C int, so 4294967301 was 5 and 4294967295 was -1.

:- initialization(main).

show(G, T) :- catch((G -> R = T ; R = no), error(E, _), R = E), writeq(R), nl.

huge(1180591620717411303429).
huge(-1180591620717411303429).
huge(4294967301).
huge(4294967295).
huge(9223372036854775807).

each(N, G, T) :- forall(huge(N), show(G, T)).

unget(N, C) :-
	open('integer_argument_ranges.tmp', read, S),
	catch((unget_code(S, N), get_code(S, C)), E, true),
	close(S),
	(nonvar(E) -> throw(E) ; true).

main :-
	writeln(codes), each(N, atom_codes(A, [N]), A),
	each(N1, number_codes(A1, [N1]), A1),
	each(N2, char_code(A2, N2), A2),
	each(N3, put_code(N3), put),
	writeln(unget),
	open('integer_argument_ranges.tmp', write, S), write(S, hello), close(S),
	each(N4, unget(N4, C4), C4),
	show(unget(0'x, C5), C5), show(unget(-1, C6), C6),
	delete_file('integer_argument_ranges.tmp'),
	writeln(sub_atom), each(N7, findall(B-X, sub_atom(abcde, B, N7, 1, X), L7), L7),
	each(N8, findall(B-X, sub_atom(abcde, N8, B, 1, X), L8), L8),
	writeln(op), each(N9, op(N9, xfx, ===>), op),
	writeln(random_bytes), each(N10, crypto_n_random_bytes(N10, _), bytes),
	show((crypto_n_random_bytes(5, Bs), length(Bs, Len)), Len),
	writeln(tm), each(N11, posix_mktime(tm(N11,1,1,1,1,100,0,0,0), T11), T11),
	each(N12, posix_strftime('%Y', _, tm(1,1,1,1,1,N12,0,0,0)), strftime),
	show(posix_strftime('%Y', Y, tm(1,1,1,1,1,105,0,0,0)), Y),
	show(posix_mktime(tm(a,1,1,1,1,100,0,0,0), T13), T13),
	writeln(csv), each(N14, parse_csv_line("a,b,c,d,e", R14, [arity(N14)]), R14),
	show(parse_csv_line("a,b", R15, [arity(2)]), R15),
	show(parse_csv_line("a,b", R16, [arity(-1)]), R16),
	writeln(limit), show(call_with_inference_limit(true, 1180591620717411303429, R17), R17).
