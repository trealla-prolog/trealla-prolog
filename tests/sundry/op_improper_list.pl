% op/3 with a list that isn't proper made the operators before the fault, and a last atom tail too:
% [a|b] made b an operator and [a|f(x)] succeeded. Now the whole list is checked first, and nothing is made.

:- initialization(main).

t(Name, G) :- catch((G -> R = yes ; R = no), error(E, _), R = E), writeq(Name-R), nl.

made(L) :- findall(A, (member(A, [zq1,zq2,zq3,zq4,zq5,zq6,zq7,zq8,zq9]), current_op(_, _, A)), L).

main :-
	t(atom_tail, op(700, xfx, [zq1|zq2])),
	t(compound_tail, op(700, xfx, [zq3|f(x)])),
	t(open_tail, op(700, xfx, [zq4|_])),
	t(var_element, op(700, xfx, [zq5, _])),
	t(number_element, op(700, xfx, [zq6, 1])),
	made(L1), writeq(none_made-L1), nl,
	t(proper, op(700, xfx, [zq7, zq8])),
	t(single, op(700, xfx, zq9)),
	made(L2), writeq(made-L2), nl.
