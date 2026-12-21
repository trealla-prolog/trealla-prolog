% posix_ctime/2 gave ctime_r()'s NULL for a time it can't show to make_cstring: a crash. It and posix_gmtime/2 and
% posix_localtime/2 also read a bigint's pointer as the time, and now fail for one. A year past an int is NULL from
% glibc's and macOS's ctime_r() but a text from OpenBSD's, so there only getting an answer is checked.

:- initialization(main).

main :-
	forall(member(T, [100000000000000000, -100000000000000000]),
		(	(posix_ctime(T, _) ; true), (posix_gmtime(T, _) ; true), (posix_localtime(T, _) ; true),
			writeq(T-answered), nl
		)),
	T = 100000000000000000000,
	(posix_ctime(T, _) -> R1 = ok ; R1 = fail),
	(posix_gmtime(T, _) -> R2 = ok ; R2 = fail),
	(posix_localtime(T, _) -> R3 = ok ; R3 = fail),
	writeq(T-R1-R2-R3), nl,
	posix_gmtime(86400, G), writeq(G), nl.
