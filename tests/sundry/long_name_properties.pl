% A predicate's property clause was formatted into 1024 bytes, so with a long name it was cut short, read as a
% syntax error and lost: a meta_predicate/1 declaration of one had no meta_predicate property.

:- initialization(main).

main :-
	length(Cs, 2000), maplist(=(a), Cs), atom_chars(N, Cs),
	H =.. [N, 0, ?], meta_predicate(H),
	G =.. [N, _, _],
	(predicate_property(G, meta_predicate(M)) -> functor(M, MN, MA), atom_length(MN, L), arg(1, M, A1), writeq(meta(L/MA, A1)) ; write(no_meta)), nl,
	length(Ds, 3000), maplist(=(b), Ds), atom_chars(D, Ds),
	dynamic(D/1),
	DG =.. [D, _],
	(predicate_property(DG, dynamic) -> writeln(dynamic) ; writeln(not_dynamic)).
