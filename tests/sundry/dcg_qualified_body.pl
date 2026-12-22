:- initialization(main).

% M:Body puts M on what calls something and nothing else, as in SWI. foo:[a] in a body was a call of foo:'.'/4, and
% phrase(foo:[a], L) wanted a module foo.

nt --> [n].
r1 --> [b], lists:[a].
r2 --> lists:([a],[b]), nomod:([c];[d]).
r3 --> nomod:(user:nt, !, "x").
r4(M) --> M:[a], M:nt.
r5(B) --> nomod:B.
r6 --> nomod:phrase([a]).
r7(X) --> user:{X = 1}, user:call(nt).
r8 --> nomod:nt.

p(L) :- phrase(nomod:([a],[b]), L).
p2(L) :- phrase(nomod:nt, L).

t(G) :- catch(findall(G, G, L), error(E,_), L = E), print(L), nl.

main :-
	t(phrase(r1, _)), t(phrase(r2, _)), t(phrase(r3, _)), t(phrase(r4(user), _)), t(phrase(r5([a]), _)),
	t(phrase(r5(nt), _)), t(phrase(r6, _)), t(phrase(r7(_), _)), t(p(_)),
	t(phrase(nomod:[a], _)), t(phrase(nomod:"ab", [a,b,c], _)), t(phrase(nomod:[], _)), t(phrase(nomod:([a]->[b];[c]), _)),
	t(phrase((nomod:!,[b]), _)), t(phrase(nomod:lists:[a], _)), t(phrase(nomod:([a],user:nt), _)), t(phrase((_:[a],[b]), _)),
	t(phrase(nomod:nt, _)), t(phrase(nomod:{true}, _)), t(phrase(nomod:_, _)), t(phrase(nomod:1, _)), t(phrase(1:[a], _)),
	t(phrase((nomod:(\+[a]),[b]), _)), t(phrase(lists:([a],nosuch), _)), t(phrase(nomod:r5, [a], _, [])),
	% a clause's goal creates the module it names, so last
	t(phrase(r8, _)), t(p2(_)), t(phrase(nomod:nt, _)),
	listing(r2//0), listing(r4//1), listing(r5//1), listing(r6//0), listing(r7//1),
	halt.
