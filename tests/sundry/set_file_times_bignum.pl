% posix_set_file_times/3 took a bigint or rational time as its cell's pointer, setting some other time. A rational
% is now read by value, and a bigint, or a time past time_t, is domain_error(small_integer_range) as in sleep/1.
% WASI has no posix file calls, so each check passes there.

:- initialization(main).

check(Name, G) :-
	(	catch(G, error(resource_error(posix_files_unavailable), _), true)
	->	R = ok
	;	R = failed
	),
	writeq(Name-R), nl.

range_error(G) :- catch((G, fail), error(domain_error(small_integer_range, _), _), true).

main :-
	F = 'tmp_set_file_times_bignum.txt',
	open(F, write, S), close(S),
	Big is 2^70,
	check(big_access, range_error(posix_set_file_times(F, Big, 1000))),
	check(big_modified, range_error(posix_set_file_times(F, 1000, Big))),
	check(huge_float, range_error(posix_set_file_times(F, 1.0e30, 1000))),
	Half is 2000000001 rdiv 2,
	check(rational, (posix_set_file_times(F, 1000, Half), posix_file_times(F, _, M, _), M =:= 1000000000)),
	check(small, (posix_set_file_times(F, 1000000000, 1000000500), posix_file_times(F, _, M2, _), M2 =:= 1000000500)),
	delete_file(F).
