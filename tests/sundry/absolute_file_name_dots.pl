% absolute_file_name/2 resolves the . and .. of a path that doesn't exist by hand. A .. at the root backed over the
% start of the buffer and wrote before it; ".." and "." were matched inside names, so /tmp/x../y lost x.. and
% /tmp/a./b became /tmp/ab; a trailing /.. was left, and // kept. Each now agrees with SWI.
% Windows gives the root its drive, dropped here, and keeps a leading // as a UNC root, so none is tested.

:- initialization(main).

no_drive(X, Y) :- atom_codes(X, [D, 0':|Cs]), D >= 0'A, D =< 0'z, !, atom_codes(Y, Cs).
no_drive(X, X).

main :-
	forall(
		member(F, ['/zz_a/b/../c', '/../zz', '/zz_a/../../zz', '/zz_tmp/a./b', '/zz_tmp/x../y', '/zz_a/b/..',
			'/zz_a/./b', '/zz_a/b/../../../c', '/zz_a//b/../c', '/zz_a/b/', '/zz_a/b/../', '/zz_a/b/.',
			'/zz_a/b/./', '/..', '/zz_a/..', '/zz_a/../']),
		(absolute_file_name(F, X0), no_drive(X0, X), writeq(F-X), nl)).
