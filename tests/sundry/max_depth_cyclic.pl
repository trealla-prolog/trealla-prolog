% Under max_depth a cyclic argument printed a variable name at the cutoff (f(f(X)), f(f(f(f(__G_))))), a cyclic
% list stopped at its first loop ([a|...]) where an acyclic one runs to the limit, ignore_ops wrote .(,...), and
% double_quotes(true) wrote a cyclic chars list as "aa"||L.

:- initialization(main).

t(G) :- catch((call(G) -> true ; write(failed)), E, (write(caught(E)))), nl.

main :-
	t((X = f(X), write_term(X, [max_depth(2)]))),
	t((X = f(X), write_term(X, [max_depth(4)]))),
	t((Y = g(1,Y), write_term(Y, [max_depth(3)]))),
	t((Z = h(i), write_term(f(g(Z)), [max_depth(2)]))),
	t(write_term(f(g(_)), [max_depth(2)])),
	t((L = [a|L], write_term(L, [max_depth(3)]))),
	t((M = [a,b|M], write_term(M, [max_depth(5)]))),
	t((N = f([a|N]), write_term(N, [max_depth(4)]))),
	t((P = [a|P], write_term(P, [max_depth(3), ignore_ops(true)]))),
	t(write_term([1,2,3,4,5], [max_depth(3), ignore_ops(true), quoted(true)])),
	t((C = [a|C], write_term(C, [max_depth(3), double_quotes(true), quoted(true)]))),
	t((D = [a,b|D], write_term(f(D), [max_depth(5), double_quotes(true)]))),
	t(write_term(f("ab"||T), [max_depth(5), double_quotes(true), quoted(true), variable_names(['T'=T])])),
	t((Q = [a|Q], writeq(Q))),
	t((R = f(R), writeq(R))).
