% Checking a long goal was quadratic: safe_list/5 copied the rest of a conjunction, or of nested meta-calls, for each
% goal in it, and each last call of the walk scanned all the trail its deeper calls had left, on a count the collector
% had left too high. Each part, put back, takes this past the runner's timeout.

:- initialization(main).
:- use_module(library(sandbox)).

conj(0, true) :- !.
conj(N, (X is N+1, G)) :- N1 is N-1, conj(N1, G).

nest(0, true) :- !.
nest(N, once((X is N+1, G))) :- N1 is N-1, nest(N1, G).

t(Name, G) :- (catch(G, E, (print_message(error, E), fail)) -> R = ok ; R = failed), write(Name-R), nl.

main :-
	t(conjunction, (conj(400000, G1), sandbox:safe_goal(G1))),
	t(nested, (nest(60000, G2), sandbox:safe_goal(G2))).
