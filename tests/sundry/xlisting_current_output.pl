% '$xlisting'/1 wrote its clauses' heads and bodies with printf, so with_output_to/2 caught only the trailing
% newline and the rest went to stdout. '$dlisting'/1 and '$dump_term'/2 did the same with their cell dumps.

:- initialization(main).
:- dynamic(foo/1).

foo(1).
foo(X) :- X > 2, bar(X).

bar(_).

main :-
	with_output_to(string(S), '$xlisting'(foo/1)),
	write('captured:'), nl, atom_string(A, S), writeq(A), nl,
	with_output_to(string(D), '$dlisting'(bar/1)),
	(sub_string(D, _, _, _, "'bar'") -> writeln(dlisting_captured) ; writeln(dlisting_lost)),
	with_output_to(string(T), '$dump_term'(f(a), false)),
	(sub_string(T, _, _, _, "'f'") -> writeln(dump_term_captured) ; writeln(dump_term_lost)).
