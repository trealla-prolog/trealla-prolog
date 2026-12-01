% Copying a term whose lists nest in list elements recursed once a level, and crashed about 45,000 levels down on an
% 8 MB stack. findall/3, assertz/1 and nb_setval/2 copy the same way as copy_term/2.

:- initialization(main).

pairs(0, T, T) :- !.
pairs(N, A, T) :- N1 is N-1, pairs(N1, [N, A], T).

heads(0, T, T) :- !.
heads(N, A, T) :- N1 is N-1, heads(N1, [A], T).

check(Name, T, Goal, C) :-
	write(Name), write(': '),
	(	call(Goal), C == T -> write(right) ; write(wrong) ), nl.

main :-
	N = 500000,
	\+ \+ ( pairs(N, z, P), check(copy_term, P, copy_term(P, C), C) ),
	\+ \+ ( pairs(N, z, P), check(findall, P, findall(P, true, [F]), F) ),
	\+ \+ ( heads(N, z, H), check(heads, H, copy_term(H, CH), CH) ).
