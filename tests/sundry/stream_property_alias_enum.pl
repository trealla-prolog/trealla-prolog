% stream_property(Alias, P) with P unbound gave nothing: the properties are kept by stream number, which an alias
% such as user_input never matched. As in SWI and Scryer, an alias names its stream.

:- initialization(main).

props(S, Ps) :- findall(P, (stream_property(S, P), P \= position(_), P \= line_count(_), P \= end_of_stream(_)), Ps0), msort(Ps0, Ps).

main :-
	current_input(I), props(user_input, P1), props(I, P2), (P1 == P2, P1 \== [] -> writeln(user_input_same) ; writeln(user_input_differs)),
	current_output(O), props(user_output, P3), props(O, P4), (P3 == P4, P3 \== [] -> writeln(user_output_same) ; writeln(user_output_differs)),
	(stream_property(user_error, mode(M)) -> writeq(M) ; write(none)), nl,
	open('tmp_stream_property_alias_enum.txt', write, S, [alias(spae)]),
	findall(A, stream_property(spae, alias(A)), As), writeq(As), nl,
	(stream_property(spae, mode(M2)) -> writeq(M2) ; write(none)), nl,
	close(S), delete_file('tmp_stream_property_alias_enum.txt').
