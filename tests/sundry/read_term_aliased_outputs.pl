% read_term/3's outputs may be one variable: each is bound in turn, and a later one must see the earlier binding.

:- initialization(main).

rd(Text, T, Opts) :-
	open_string(Text, S),
	call_cleanup(read_term(S, T, Opts), close(S)).

t(Name, G) :-
	(	catch(G, E, (write(Name-E), nl, fail)) -> write(Name-yes) ; write(Name-no) ), nl.

main :-
	t(atom_to_term, atom_to_term('foo(X)', T1, T1)),
	t(atom_to_term_atom, atom_to_term(foo, T2, T2)),
	t(atom_to_term_plain, (atom_to_term('foo(X, Y)', T3, B3), T3 = foo(A3, _), B3 = ['X'=A3, 'Y'=_])),
	t(from_atom, read_term_from_atom('foo(X)', T4, [variable_names(T4)])),
	t(term_string, term_string(T5, "foo(X)", [variable_names(T5)])),
	t(names_singletons_differ, rd("f(X,X). ", _, [variable_names(V6), singletons(V6)])),
	t(names_singletons_same, rd("f(X). ", _, [variable_names(V7), singletons(V7)])),
	t(vars_singletons_differ, rd("f(X,Y,Y). ", _, [variables(V8), singletons(V8)])),
	t(vars_names_empty, rd("a. ", _, [variables(V9), variable_names(V9)])),
	t(term_is_vars, rd("a. ", T10, [variables(T10)])),
	t(term_is_vars_nil, rd("[]. ", T11, [variables(T11)])),
	t(eof_term_is_vars, rd("", T12, [variables(T12)])),
	t(eof_names_nil, rd("", T13, [variable_names(T13)])),
	t(plain, (rd("g(A, _, B). ", T14, [variable_names(N14), variables(V14)]),
		T14 = g(P, _, Q), N14 = ['A'=P1, 'B'=Q1], P == P1, Q == Q1, length(V14, 3))).
