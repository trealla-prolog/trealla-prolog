% A cyclic answer of findall/3, bagof/3 or setof/3 has its cycles cut while queued and rejoined after, the compounds
% around each point still marked ground from when it held an atom: cyclic_term/1 stopped at them and said no.

t(Name, G) :- catch((G -> R = yes ; R = no), E, R = caught(E)), write(Name-R), nl.
main :-
	X = f(X), t(direct_cyclic, cyclic_term(X)),
	t(findall_cyclic, (findall(X, true, [C2]), cyclic_term(C2))),
	t(findall_acyclic, (findall(X, true, [C2b]), acyclic_term(C2b))),
	t(findall_list, (findall(X, true, L), cyclic_term(L))),
	Y = g(a, Y), t(findall_cyclic2, (findall(Y, true, [C5]), cyclic_term(C5))),
	t(bagof_cyclic, (bagof(X, true, [C7]), cyclic_term(C7))),
	t(setof_cyclic, (setof(X, true, [C8]), cyclic_term(C8))),
	Z = h(k(Z), b), t(inner, (findall(Z, true, [C9]), cyclic_term(C9))),
	W = w(1, [W|T], T), t(open_tail, (findall(W, true, [C10]), cyclic_term(C10))),
	t(deep, (findall(p(q, X), true, [C11]), cyclic_term(C11), arg(2, C11, A11), cyclic_term(A11))),
	t(copy_then, (findall(X, true, [C12]), copy_term(C12, D12), cyclic_term(D12))),
	t(ground_c, (findall(X, true, [C13]), ground(C13))),
	t(acyclic_ok, (findall(f(a, _), true, [C14]), acyclic_term(C14))),
	t(two_solns, (findall(X, member(_, [1,2]), [C15, C16]), cyclic_term(C15), cyclic_term(C16))).

:- initialization(main).
