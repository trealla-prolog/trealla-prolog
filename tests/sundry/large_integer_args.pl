% Integers past 32 bits were cut to them: arg(4294967297, f(a), X) gave a, functor(X, foo, 4294967297) foo(_),
% findnsols(4294967297, ...) one solution and findnsols(2147483648, ...) a domain error, and current_predicate/1
% found foo/4294967297 for foo/1. As in SWI, they are the integers they are.

:- initialization(main).

foo(1).

t(G) :- catch((G -> R = true ; R = false), error(E, _), R = E), writeq(R), nl.

main :-
	t(arg(4294967297, f(a), _)),
	t(arg(10000000000000000000000, f(a), _)),
	t(functor(_, foo, 4294967297)),
	t(functor(_, foo, 4294967295)),
	t((findnsols(4294967297, Y, member(Y, [a,b,c]), L1), L1 == [a,b,c])),
	t((findnsols(2147483648, Y, member(Y, [a,b,c]), L2), L2 == [a,b,c])),
	t((findnsols(10000000000000000000000, Y, member(Y, [a,b,c]), L3), L3 == [a,b,c])),
	t(findnsols(-10000000000000000000000, Y, member(Y, [a,b,c]), _)),
	t(current_predicate(foo/4294967297)),
	t(current_predicate(foo/10000000000000000000000)),
	t(current_predicate(foo/1)).
