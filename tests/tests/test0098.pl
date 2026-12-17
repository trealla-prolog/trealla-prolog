:- initialization(main).
:- use_module(library(dif)).

main :-
	dif([],A), A=B*A,
	write_term(A,[max_depth(5),variable_names(['B'=B])]), nl.
