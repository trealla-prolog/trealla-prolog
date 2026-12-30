% 100 predicates whose bodies take a while to compile, as the end of the load does.

goals(0, R, R = ok) :- !.
goals(N, R, (( N > 0 -> true ; fail ), \+ N < 0, Gs)) :- N1 is N-1, goals(N1, R, Gs).

term_expansion(many, Cs) :-
	findall((H :- Gs), ( between(1, 100, I), atomic_concat(many_, I, P), H =.. [P,R], goals(40, R, Gs) ), Cs).

many.
