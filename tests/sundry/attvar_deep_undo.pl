% An attributed variable at each level of a deep catch/3 nest made it quadratic, twice: each exit moved the undo items
% gathered below it to the choice below one at a time, and later had a waiting collection count them all again.

:- initialization(main).
:- use_module(library(freeze)).

caught(0) :- !.
caught(N) :- M is N-1, freeze(_, true), catch(caught(M), _, true).

time(N, T) :- statistics(cputime, T0), caught(N), statistics(cputime, T1), T is T1-T0.

% Ten times as deep takes about ten times as long, not a hundred. The collection falls due at about 110,000.
main :-
	time(12000, T1), time(120000, T2),
	( T2 < 30*T1+0.5 -> R = ok ; R = slow(T1, T2) ), write(caught-R), nl.
