% An exception out of a findall/3 takes the answers so far with it: they used to come back in the next chunk of a
% findnsols/4 backtracked into later, as [a,2] for [2], and what they held was never freed.

:- initialization(main).

leave :- catch(findall(Y, (member(Y, [a,b]), (Y == b -> throw(x) ; true)), _), x, true).

leave2 :- catch(findall(Z, (member(Z, [p,q]), findall(Y, (member(Y, [a,b]), (Z-Y == q-b -> throw(x) ; true)), _)), _), x, true).

leave_nsols :- catch((findnsols(3, Y, (member(Y, [a,b,c,d]), (Y == d -> throw(x) ; true)), _), fail), x, true).

leave_cleanup :- catch(findall(Y, setup_call_cleanup(true, (member(Y, [a,b]), (Y == b -> throw(x) ; true)), findall(Z, member(Z, [c,d]), _)), _), x, true).

chunks(Name, N, G) :-
	(   findnsols(N, X, member(X, [1,2,3,4,5]), L), write(Name-L), nl, call(G), fail
	;   true
	).

main :-
	chunks(one, 1, leave),
	chunks(two, 2, leave),
	chunks(nested, 2, leave2),
	chunks(nsols, 2, leave_nsols),
	chunks(cleanup, 2, leave_cleanup),
	chunks(twice, 2, (leave, leave2)),
	findall(X-L, (member(X, [1,2]), leave, findall(X, member(_, [_,_]), L)), Ls),
	write(Ls), nl,
	findall(X, (member(X, [1,2,3]), leave2), Xs),
	write(Xs), nl.
