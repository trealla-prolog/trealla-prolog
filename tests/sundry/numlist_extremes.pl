% numlist/3 counted (To - From) + 1 in a signed long long, so min_integer to max_integer overflowed to an empty
% list, and a list ending at max_integer stepped past it. Too long a list is now a resource error.

:- initialization(main).

t(G, L) :- catch((G -> R = L ; R = false), error(E, _), R = E), writeq(R), nl.

main :-
	Max is 9223372036854775807, Min is -Max - 1,		% the ends of a 64-bit integer
	t(numlist(Min, Max, L1), L1),
	Max2 is Max - 2, t(numlist(Max2, Max, L2), L2),
	Min2 is Min + 2, t(numlist(Min, Min2, L3), L3),
	t(numlist(-1, 1, L4), L4),
	t(numlist(1, 0, L5), L5).
