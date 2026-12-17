% An attributed variable at each level of a deep catch/3 nest made it quadratic: each exit moved the undo items
% gathered below it to the choice below one at a time. They go all at once now.

:- initialization(main).
:- use_module(library(freeze)).

caught(0) :- !.
caught(N) :- M is N-1, freeze(_, true), catch(caught(M), _, true).

main :-
	( caught(240000) -> R = ok ; R = failed ),
	write(catch-R), nl.
