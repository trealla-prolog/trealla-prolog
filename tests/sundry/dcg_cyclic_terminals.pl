% A cyclic terminal list in a DCG body was walked until memory gave out, by '$dcg_rule'/2 and phrase/2 alike.
% As in SWI and Scryer it is type_error(list, L); a string tail is still walked as a list.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), (E = type_error(T, _) -> R = type_error(T) ; R = E)), writeq(R), nl.

main :-
	L = [a|L], M = [a, b, c|M],
	t('$dcg_rule'((x --> L), _)),
	t('$dcg_rule'((x --> M), _)),
	t('$dcg_rule'((x, L --> []), _)),
	t('$dcg_rule'((x --> y, L), _)),
	t(phrase(L, [a, a])),
	t('$dcg_rule'((x --> [L]), _)),
	'$dcg_rule'((x --> [a, b|"cdef"]), C1), numbervars(C1, 0, _), print(C1), nl,
	t(phrase([a, b|"cd"], [a, b, c, d])).
