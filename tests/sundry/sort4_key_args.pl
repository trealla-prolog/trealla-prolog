% sort/4 with a Key checks every element has that argument before sorting, raising SWI's errors, and keysort/2 takes
% only -/2 pairs (#1209). A Key past 127 no longer wraps, and the arguments of an atom past a compound are not read.

:- initialization(main).

t(Name, G, S) :-
	catch((call(G) -> R = S ; R = fail), E, R = E),
	write(Name), write(': '), print(R), nl.

main :-
	t(instantiated_out_0, sort(0, @<, [3, 1, 2, 1], [1, 2, 3]), yes),
	t(instantiated_out_2, sort(2, @<, [f(1, b), f(2, a)], [f(2, a), f(1, b)]), yes),
	t(atom_after_compound, sort(2, @<, [f(1, 5), z], S1), S1),
	t(atom_alone, sort(2, @<, [z], S2), S2),
	t(short_compound, sort(2, @<, [g(1), z], S3), S3),
	t(variable_element, sort(1, @<, [f(1), _], S4), S4),
	t(list_element, sort(3, @<, [f(1, 2, 3), [a, b]], S5), S5),
	t(string_element, sort(2, @>=, ["ba", "ab"], S6), S6),
	t(key_128, (length(L1, 128), append(_, [2], L1), length(L2, 128), append(_, [1], L2),
		F1 =.. [f|L1], F2 =.. [f|L2], sort(128, @<, [F1, F2], [F|_]), arg(128, F, K)), K),
	t(key_257, sort(257, @<, [g(1, 2), f(3, 1)], S7), S7),
	t(key_big, sort(100000000000000000000, @<, [f(1)], S8), S8),
	t(key_big_empty, sort(100000000000000000000, @<, [], S9), S9),
	t(string_input, sort(0, @<, "cba", S10), S10),
	t(dedup_on_key, sort(1, @<, [f(1, b), f(1, a), f(0, c)], S11), S11),
	t(keep_on_key, sort(1, @>=, [f(1, b), f(1, a), f(2, c)], S12), S12),
	t(keysort_unary_minus, keysort([1-a, -(a)], S13), S13),
	t(keysort_ternary_minus, keysort([-(a, b, c)], S14), S14),
	t(keysort_out_unary_minus, keysort([1-a], [-(a)]), yes),
	t(keysort_order, keysort([b-1, a-2, b-0, a-1], S15), S15).
