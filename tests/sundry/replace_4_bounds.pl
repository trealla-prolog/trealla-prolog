% replace/4 matched with strncmp: a search text longer than the rest of the source could match and wrap the length
% (a bus error), an empty one looped for ever, and a NUL in the text cut the compare short.

:- initialization(main).

t(Src, Old, New) :- catch((replace(Src, Old, New, R), length(R, N), Out = N-R), error(E, _), Out = E), writeq(Out), nl.

main :-
	atom_concat(abcdefghijklmnopqrstuvwxyz, '0123456789', A),
	atom_concat(A, '\x0\b', S),
	t(A, S, z),
	t(abc, '', x),
	t('a\x0\c', 'a\x0\b', z),
	t('a\x0\b-a\x0\b', 'a\x0\b', z),
	t(abcabc, bc, 'XY'),
	t(ab, abc, z),
	t('été', 'é', e),
	t(aaa, aa, b),
	t(abc, abc, '').
