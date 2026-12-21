% stream_property/2 wrote each stream's facts into an 8 KB buffer, moving on by what snprintf() would have written:
% an alias near that size ran past the buffer, and the facts after it came out garbled or crashed.

:- initialization(main).

main :-
	length(L, 8150), maplist(=(0'a), L), atom_codes(A, L),
	open('stream_property_long_alias.tmp', write, S, [alias(A)]),
	findall(P, stream_property(S, P), Ps),
	(memberchk(alias(A), Ps) -> writeln(alias_found) ; writeln(alias_missing)),
	(memberchk(mode(write), Ps) -> writeln(mode_found) ; writeln(mode_missing)),
	close(S),
	delete_file('stream_property_long_alias.tmp').
