% absolute_file_name/2 resolves the . and .. of a path that doesn't exist by hand. A .. at the root backed over the
% start of the buffer and wrote before it; ".." and "." were matched inside names, so /tmp/x../y lost x.. and
% /tmp/a./b became /tmp/ab; a trailing /.. was left, and // kept. Each now agrees with SWI.

:- initialization(main).

main :-
	forall(
		member(F, ['/zz_a/b/../c', '/../zz', '/zz_a/../../zz', '/zz_tmp/a./b', '/zz_tmp/x../y', '/zz_a/b/..',
			'/zz_a/./b', '/zz_a/b/../../../c', '/zz_a//b/../c', '/zz_a/b/', '/zz_a/b/../', '/zz_a/b/.', '//zz_a/../b',
			'/zz_a/b/./', '/..', '/zz_a/..', '/zz_a/../']),
		(absolute_file_name(F, X), writeq(F-X), nl)).
