% consult(M:File) made a new module M even when there was one: consult(user:File) made a second user, so what it
% loaded was not seen, and two files loaded into m1 went to two modules m1. As in SWI, they go into the one there is.

:- initialization(main).

t(G) :- catch((G -> R = true ; R = false), error(E, _), R = E), writeq(R), nl.

main :-
	consult(user:'consult_into_module/cim_a'),
	t(foo(1)),
	findall(M, (current_module(M), M == user), Us), length(Us, NU), writeq(user_modules(NU)), nl,
	consult(m1:'consult_into_module/cim_b'),
	consult(m1:'consult_into_module/cim_c'),
	t(m1:bar(2)),
	t(m1:baz(3)),
	findall(M, (current_module(M), M == m1), Ms), length(Ms, NM), writeq(m1_modules(NM)), nl.
