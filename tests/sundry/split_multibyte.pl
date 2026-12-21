% split/4 stepped one byte past the separator it found, so the rest of a multibyte one began the right-hand part:
% split("a→b", "→", L, R) gave R = ['\x6\','\x12\',b].

:- initialization(main).

t(S, Sep) :- split(S, Sep, L, R), writeq(L/R), nl.

main :-
	t("a→b", "→"),
	t("a→  b", "→"),
	t("→", "→"),
	t("aéb", "é"),
	t("a,b", ","),
	t("a,", ",").
