% A CSV line with no fields, empty or blank and trimmed, put nothing on the heap, and ending the row returned what
% was there before: parse_csv_line('', R) gave the goal itself, and a blank line in a file repeated the row before.

:- initialization(main).

t(G, R) :- (catch(G, error(E, _), R = E) -> writeq(R) ; write(failed)), nl.

main :-
	F = 'tmp_csv_no_fields.csv',
	open(F, write, W), write(W, 'a,b\n   \nc,d\n'), close(W),
	t(parse_csv_line('', R1), R1),
	t(parse_csv_line('   ', R2, [trim(true)]), R2),
	t(parse_csv_line('', R3, [functor(f)]), R3),
	t(parse_csv_line('', R4, [arity(2)]), R4),
	t(parse_csv_line(' x ', R5, [trim(true)]), R5),
	t(parse_csv_line('', _, [functor(g), assert(true)]), ok),
	findall(N, current_predicate(g/N), Ns), writeq(Ns), nl,
	parse_csv_file(F, [functor(r), trim(true)]),
	findall(r(A, B), r(A, B), Rows), writeq(Rows), nl,
	delete_file(F).
