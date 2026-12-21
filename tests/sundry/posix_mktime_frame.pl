% posix_mktime/2 looked its tm/9 arguments up in the output's frame, so arguments bound in another frame were read
% from the wrong one: through mk/1 here they were unbound, or other terms altogether.

:- initialization(main).

mk(T) :- catch((posix_mktime(T, X), R = X), error(E, _), R = E), (integer(R) -> writeln(integer) ; writeq(R), nl).

main :-
	S = 0, Mi = 0, H = 0, D = 1, Mo = 0, Y = 100,
	mk(tm(S, Mi, H, D, Mo, Y, 0, 0, 0)),
	mk(tm(_, 0, 0, 1, 0, 100, 0, 0, 0)),
	mk(tm(a, 0, 0, 1, 0, 100, 0, 0, 0)).
