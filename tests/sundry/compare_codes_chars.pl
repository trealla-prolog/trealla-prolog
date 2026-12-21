% A packed code list and a packed char list each compared less than the other, so sorting them depended on their
% order. A code is a number, which comes before an atom, so the codes come first either way round.

:- initialization(main).

main :-
	atom_codes(ab, C), atom_chars(ab, Ch),
	compare(O1, C, Ch), compare(O2, Ch, C), writeq(O1/O2), nl,
	compare(O3, [97,98], [a,b]), compare(O4, [a,b], [97,98]), writeq(O3/O4), nl,
	msort([Ch, C], S1), msort([C, Ch], S2), (S1 == S2 -> writeln(same_sort) ; writeln(sort_differs)),
	sort(0, @>=, [C, Ch], S3), writeq(S3), nl.
