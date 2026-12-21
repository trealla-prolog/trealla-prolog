% A body nested deep on the left, as folding goals into (Acc, G) builds, was walked by recursing into each left argument,
% and call/1 of one 150000 deep overflowed the C stack (a segfault), as did assertz/1 a little deeper. call/1 now walks
% it without recursing; assertz/1 of one too deep for the stack raises resource_error(stack).

:- initialization(main).
:- dynamic(p/0).

left(0, true) :- !.
left(N, (G, true)) :- N1 is N - 1, left(N1, G).

lefto(0, true) :- !.
lefto(N, (G ; fail)) :- N1 is N - 1, lefto(N1, G).

main :-
	left(150000, B), (call(B) -> writeln(called) ; writeln(failed)),
	left(150000, B1), X = true, (call((B1, X)) -> writeln(called_with_var) ; writeln(failed_with_var)),
	left(1000, B2), assertz((p :- B2)), (p -> writeln(asserted_ran) ; writeln(asserted_failed)), retract((p :- _)),
	lefto(200, B3), Y = true, (call((B3, Y)) -> writeln(disjunction_called) ; writeln(disjunction_failed)),
	lefto(200, B4), assertz((p :- B4)), (p -> writeln(disjunction_ran) ; writeln(disjunction_failed)).
