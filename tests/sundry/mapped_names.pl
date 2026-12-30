% Part of a mapped file, as split_string/4 gives it, has the rest of the file after it and not a NUL. Used as a name, of a
% functor, key, alias, module or file, it was all the rest of the file, posix_unlink/1 looking for a file so called; a
% CSV line went on into the next, and a regular expression matched past the text's end. As a stream it crashed.

:- initialization(main).

:- dynamic(foo/1).
foo(1).

file('tmp.mapped_names').

save(F, Cs) :- open(F, write, S, [type(binary)]), forall(member(C, Cs), put_byte(S, C)), close(S).

parts(Text, Ps) :-
	file(F), atom_codes(Text, Cs), save(F, Cs),
	open(F, read, S, [mmap(M)]), close(S), split_string(M, "|", "", Ps).

t(Label, Goal, X) :-
	write(Label), write(' '),
	(	catch(Goal, E, true) -> ( nonvar(E) -> ( E = error(F, _) -> true ; F = E ), print(threw(F)) ; print(X) )
	;	write(no)
	), nl.

names :-
	parts('foo|user|m1|s1|k1|b1|xfx|tmp.mapped_other|zz', [Foo,User,M1,S1,K1,B1,_,Other|_]),
	t(univ, (G =.. [Foo,2], assertz(G), findall(X, foo(X), Xs)), Xs),
	t(nb_setval, (nb_setval(K1, 7), nb_getval(k1, V1), nb_getval(K1, V2)), V1-V2),
	t(bb_put, (bb_put(B1, 8), bb_get(b1, V3), bb_get(B1, V4)), V3-V4),
	t(flag, (flag(K1, _, 5), flag(k1, V5, 6)), V5),
	t(module, (User:foo(Y) -> true), Y),
	t(current_module, current_module(User), yes),
	t(abolish, (abolish(Foo/1), findall(X, foo(X), Ys)), Ys),
	t(alias, (file(F), open(F, read, S, [alias(S1)]), stream_property(S, alias(A)), get_char(S1, C), close(S1)), A-C),
	t(format, format(Foo, x, []), yes),
	t(mutex, ( current_prolog_flag(threads, true) -> mutex_create(M, [alias(M1)]), mutex_lock(M1), mutex_unlock(M1), mutex_destroy(m1) ; M = m1 ), M),
	atom_chars(OtherA, Other), save(OtherA, [0'x]),
	t(file_mode, catch(posix_file_type(Other, T), error(resource_error(_), _), T = regular), T),		% WebAssembly has neither
	t(unlink, (catch(posix_unlink(Other), error(resource_error(_), _), delete_file(Other)), (exists_file(OtherA) -> R = there ; R = gone)), R).

lines :-
	parts('a,"b c",d|e\nf,g|\n h , i\nj,k', [L1,L2,L3]),
	t(csv, parse_csv_line(L1, R1), R1),
	t(csv_line, parse_csv_line(L2, R2), R2),
	t(csv_trim, parse_csv_line(L3, R3, [trim(true)]), R3),
	t(csv_empty, (parts('\nx|', [L5|_]), parse_csv_line(L5, R5)), R5),
	t(csv_functor, (parts('a,b|row|z', [L4,Row|_]), parse_csv_line(L4, R4, [functor(Row)])), R4).

regexes :-
	parts('ab+|xabby|o.*|foo|b$', [P1,T1,P2,T2,P3]),
	t(sre_compile, (sre_compile(P1, Re), sre_matchp(Re, T1, X1, R1)), X1-R1),
	t(sre_match, sre_match(P2, T2, X2, R2), X2-R2),
	t(sre_subst, sre_subst("b$", "ab", X3, R3), X3-R3),
	t(sre_end, sre_match(P3, T1, X4, R4), X4-R4),
	t(sre_past, sre_match("o.o", T2, X5, R5), X5-R5),
	t(sre_all, sre_match_all("o", T2, L6), L6),
	t(sre_nul, (atom_codes(A, [0'a,0,0'b]), sre_match("b", A, X7, _)), X7),
	t(sre_nul_class, (atom_codes(Nul, [0]), sre_match("[ab]", Nul, X9, _)), X9),
	t(sre_nul_not_class, (sre_match("[^ab]", A, X10, _), atom_codes(X10, L10)), L10),
	file(F), save(F, [0'a,0xE2,0x82]), open(F, read, S, [mmap(M)]), close(S),
	t(sre_cut_char, (sre_match("a.", M, X8, R8), length(X8, N8)), N8-R8).

terms :-
	parts('Xyz|foo(a). bar.|baz|bar', [V1,T1,T2,Bar|_]),
	t(variable_names, with_output_to(atom(A1), write_term(f(V), [variable_names([V1=V])])), A1),
	t(read_chars, (read_term_from_chars_(X1, T1, R1), read_term_from_chars_(X2, R1, R2)), X1-X2-R2),
	t(read_chars_end, read_term_from_chars_(X3, T2, R3), X3-R3),
	t(thread_local, (thread_local(Bar/1), findall(X, bar(X), Xs)), Xs).

main :- names, lines, regexes, terms, file(F), delete_file(F), halt.
