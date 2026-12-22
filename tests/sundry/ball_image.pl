% A ball goes to its catchers as a copy of its cells, where it was printed and read back: '$VAR'(1), a deep term and
% a builtin's culprit come back whole (the text cut a culprit at depth 10), as do cycles (throw_cyclic.pl), and the write
% options a throw cut short are still cleared, as printing the ball did.

:- initialization(main).

t(Label, Goal) :-
	(   catch(Goal, E, true)
	->  (var(E) -> R = ok ; R = E)
	;   R = failed
	),
	format("~w: ~q~n", [Label, R]).

deep(0, z) :- !.
deep(N, s(T)) :- N1 is N-1, deep(N1, T).

main :-
	t(sharing, (catch(throw(f(X1,Y1,X1,Y1)), f(A1,B1,C1,D1), true), A1 == C1, B1 == D1, A1 \== B1)),
	t(fresh_vars, (catch(throw(f(X2)), f(Y2), true), var(X2), var(Y2), X2 \== Y2)),
	t(dollar_var, (catch(throw(f('$VAR'(1), '$VAR'('Foo'))), f(A3, B3), true), A3 == '$VAR'(1), B3 == '$VAR'('Foo'))),
	T4 = f(g(h(i(j(k(l(m(n(o(p(q))))))))))),
	t(deep_culprit, (catch(atom_length(T4, _), error(type_error(atom, C4), _), true), C4 == T4)),
	numlist(1, 20, L5),
	t(long_culprit, (catch(atom_length(L5, _), error(type_error(atom, C5), _), true), C5 == L5)),
	deep(100000, D6),
	t(deep_ball, (catch(throw(D6), E6, true), E6 == D6)),
	t(cyclic_ball, (X7 = f(X7), catch(throw(X7), E7, true), cyclic_term(E7), E7 == X7)),
	B8 is 2^100,
	t(two_catchers, (catch(catch(throw(b(B8, "str")), nomatch, true), b(C8, S8), true), C8 == B8, '$string'(S8))),
	F9 = 'ball_image_slice.tmp',
	setup_call_cleanup(open(F9, write, W9), write(W9, 'line one\n'), close(W9)),
	t(string_outlives_stream, (catch(setup_call_cleanup(open(F9, read, S9), (read_line_to_string(S9, L9), throw(l(L9))), close(S9)), l(Z9), true), atom_string(A9, Z9), A9 == 'line one')),
	delete_file(F9),
	T10 = f(g(h(i(j(k(l)))))),
	t(write_options_cleared, (catch(format("~3W", [T10]), _, true), with_output_to(string(S10), writeq(T10)), atom_string(A10, S10), A10 == 'f(g(h(i(j(k(l))))))')).
