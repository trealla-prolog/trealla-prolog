% strip_module/3 took the goal of M:G as the cell after M's first, so a compound module was split inside:
% strip_module(f(x):g, M, T) gave M = f(x) and T = x. T is g now, as in Scryer.

:- initialization(main).

t(X) :- strip_module(X, M, T), writeq(M-T), nl.

main :-
	t(f(x):g),
	t(f(x, y):h(z)),
	t(a:b:c),
	t(m:f(x):g),
	t(1:g),
	t(m:g).
