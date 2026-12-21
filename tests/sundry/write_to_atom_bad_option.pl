% write_term_to_atom/3, write_term_to_chars/3 and write_canonical_to_atom/3 went on after a bad option's error was
% thrown: they printed a term the throw may have freed (a crash, or a use after free under ASan), then bound the output.

:- initialization(main).

t(G) :- catch(G, error(E, _), true), writeq(E), nl.

main :-
	t((numlist(1, 5000, L), write_term_to_atom(_, g(L), [foo]))),
	t((length(L2, 2000), T =.. [f|L2], write_term_to_atom(_, T, [max_depth(-1)]))),
	t((numlist(1, 5000, L3), write_term_to_chars(g(L3), [quoted(maybe)], _))),
	t((numlist(1, 5000, L4), write_canonical_to_atom(_, g(L4), [bad]))),
	catch(write_term_to_atom(A, f(x), [foo]), _, true), writeq(a(A)), nl,
	garbage_collect, writeln(done).
