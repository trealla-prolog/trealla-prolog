% print/1, format's ~p and write_term's portrayed(true) ran portray/1 in a subquery handed references into the caller's
% frames, which mean nothing there: a variable came out as another, a bound one wrote nothing and a cycle looped. Now the
% term goes over as a copy, with each variable written as it is here and a cycle cut off at ... as writeq cuts it.

:- initialization(main).

portray(g(_)) :- write('<g>').
portray(h(X)) :- write('<'), print(X), write('>').

t(Label, G) :-
	(	catch(with_output_to(atom(A), G), E, (A = '', print_message(error, E)))
	->	format("~w: ~w~n", [Label, A])
	;	format("~w: failed~n", [Label])
	).

same(Label, G1, G2) :-
	with_output_to(atom(A1), G1),
	with_output_to(atom(A2), G2),
	( A1 == A2 -> R = same ; R = A1/A2 ),
	format("~w: ~w~n", [Label, R]).

main :-
	same(var_not_portrayed, print(f(X1, g(1))), format("f(~w,<g>)", [X1])),
	same(shared_vars, print(f(A2, B2, A2, B2)), write(f(A2, B2, A2, B2))),
	same(nested_print_names, print(f(Y3, h(Y3))), format("f(~w,<~w>)", [Y3, Y3])),
	t(bound_vars, (X4 = f(Y4), Y4 = h(1), print(X4))),
	t(cyclic_arg, (X5 = f(X5, g(1)), print(X5))),
	t(cyclic_list, (X6 = [g(1)|X6], print(X6))),
	t(cyclic_nested, (X7 = f(h(X7)), print(X7))),
	t(list, print([g(1), b, [g(2)|c]])),
	t(format_p, (X9 = f(X9, g(1)), format("~p ~q", [X9, X9]))),
	t(write_term_portrayed, (X10 = f(X10, g(1)), write_term(X10, [portrayed(true)]))),
	t(format_atom, (format(atom(A11), "a ~p b ~p", [h(1), g(2)]), write(A11))),
	length(L12, 100000), maplist(=(g(1)), L12),
	with_output_to(atom(A12), print(L12)), atom_length(A12, N12),
	format("long_list: ~w~n", [N12]).
