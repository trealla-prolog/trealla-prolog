% read_term's singletons(L) listed an anonymous _ unless variable_names(_) was asked for as well.

:- initialization(main).

names(Name, L) :- findall(N, member(N=_, L), Ns), writeq(Name-Ns), nl.

main :-
	F = 'read_singletons_anon.tmp',
	open(F, write, W), write(W, 'f(Y, _, _Z, X, X, _).\n'), close(W),
	open(F, read, S1), read_term(S1, _, [singletons(L1)]), close(S1), names(alone, L1),
	open(F, read, S2), read_term(S2, _, [singletons(L2), variable_names(_)]), close(S2), names(with_names, L2),
	read_term_from_atom('g(_, A, _)', _, [singletons(L3)]), names(from_atom, L3),
	term_string(_, "h(_, B, B, _C)", [singletons(L4)]), names(term_string, L4),
	delete_file(F).
