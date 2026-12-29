% split/4 looked for its separator past the end of a part of a mapped file, in the rest of the file, and crashed.

:- initialization(main).

part(Text, Sep, N, X) :-
	open('tmp.split_mapped', write, S), write(S, Text), close(S),
	open('tmp.split_mapped', read, R, [mmap(M)]), close(R),
	split_string(M, Sep, "", Xs), nth0(N, Xs, X).

t(X, Sep) :- split(X, Sep, L, R), text(L, A), text(R, B), writeq(A/B), nl.

text(T, A) :- ( atom(T), T \== [] -> A = T ; atom_chars(A, T) ).

main :-
	part('a,bc,d,e', ",", 1, X), t(X, ","),
	part('a;b, c;d', ";", 1, Y), t(Y, ","), t(Y, ";"), t(Y, " "),
	part('a;b→;→d', ";", 1, Z), t(Z, "→"),
	t("ab,  cd,e", ","), t("ab,", ","), t(",ab", ","), t("ab,  ", ","), t("abc", ","), t("", ","), t('a\x0\b', ''),
	delete_file('tmp.split_mapped').
