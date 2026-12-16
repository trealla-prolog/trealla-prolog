% sort/4 with Sorted bound: a list that is not the result fails. Only keysort/2 requires pairs in it.

:- initialization(main).

t(G) :-
	catch((G -> R = yes ; R = no), error(E, _), R = error(E)),
	write(R), nl.

main :-
	t(sort(0, @>=, [1,2,3], [1,2,3])),
	t(sort(0, @>=, [1,2,3], [3,2,1])),
	t(sort(0, @=<, [3,1,2], [3,1,2])),
	t(sort(0, @<, [b,a,b], [a,b])),
	t(sort(0, @<, [b,a], [b,a])),
	t(sort(0, @>, [1,2], [x])),
	t(sort(0, @>, [1,2], [_,1])),
	t(sort(1, @<, [f(2),f(1)], [f(2),f(1)])),
	t(sort(1, @<, [f(2),f(1)], [f(1),f(2)])),
	t(sort(2, @>=, [g(a,1),g(b,2)], [g(b,2),g(a,1)])),
	t(sort(0, @<, [], [x])),
	% A non-list Sorted and a non-pair in keysort/2's are ISO type errors, as in GNU; SWI fails
	t(sort(0, @<, [a], foo)),
	t(keysort([b-1,a-2], [x])),
	t(keysort([b-1,a-2], [a-2,b-1])).
