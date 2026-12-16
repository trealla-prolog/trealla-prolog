% findnsols/4 chunks as in SWI: N = 0 gives [] without calling Goal, no solutions give [], and a full chunk that
% leaves Goal a choice is followed by the chunk of what remains, [] if nothing does.

:- initialization(main).

t(Name, G, L) :-
	catch(findall(L, G, Ls), error(E, _), Ls = error(E)),
	write(Name-Ls), nl.

once_cut(L) :- findnsols(2, X, member(X, [a,b,c]), L), !.

main :-
	t(none, findnsols(2, X, fail, L1), L1),
	t(n0, findnsols(0, X, (write(called), nl, member(X, [a,b])), L2), L2),
	t(n0_fail, findnsols(0, _, fail, L3), L3),
	t(exact_det, findnsols(2, X, member(X, [a,b]), L4), L4),
	t(exact_choice, findnsols(2, X, (member(X, [a,b]) ; fail), L5), L5),
	t(between4, findnsols(2, X, between(1, 4, X), L6), L6),
	t(between5, findnsols(2, X, between(1, 5, X), L7), L7),
	t(one, findnsols(1, X, member(X, [a,b]), L8), L8),
	t(more_than_all, findnsols(5, X, member(X, [a,b]), L9), L9),
	t(bound_nil, findnsols(2, _, fail, []), ok),
	t(bound_wrong, findnsols(2, _, fail, [x]), ok),
	t(bound_second_chunk, findnsols(2, X, member(X, [a,b,c,d]), [c,d]), ok),
	t(cut_after, once_cut(L10), L10),
	t(nested, (findnsols(2, X, member(X, [a,b,c]), L11), findnsols(1, Y, member(Y, L11), L12)), L11-L12),
	t(inner_findall, findnsols(1, L13, findall(Z, member(Z, [x,y]), L13), L14), L14),
	catch(findall(L16, findnsols(1, X, (member(X, [a,b]), (X == b -> throw(oops) ; true)), L16), _), E16, true),
	write(thrown(E16)), nl,
	t(repeat_loop, (between(1, 2000, _), findnsols(3, X, between(1, 7, X), _), fail ; true), ok).
