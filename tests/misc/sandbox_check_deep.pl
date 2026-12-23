% tests/sundry/sandbox_check_deep.pl at the size that also shows the trail fixes behind it: each last call of the walk
% scanned all the trail its deeper calls had left, on a count the collector had left too high. Without the sandbox fix
% or drop_reused_entries() this runs past the 120 s timeout; without gc_uncount() it took 103-114 s against 4 s, so
% each part is timed too, and one over 40 s is slow.

:- initialization(main).
:- use_module(library(sandbox)).

conj(0, true) :- !.
conj(N, (X is N+1, G)) :- N1 is N-1, conj(N1, G).

nest(0, true) :- !.
nest(N, once((X is N+1, G))) :- N1 is N-1, nest(N1, G).

t(Name, G) :-
	statistics(cputime, T0),
	(catch(G, E, (print_message(error, E), fail)) -> R0 = ok ; R0 = failed),
	statistics(cputime, T1),
	( R0 == ok, T1 - T0 > 40 -> R = slow ; R = R0 ),
	write(Name-R), nl.

main :-
	t(conjunction, (conj(400000, G1), sandbox:safe_goal(G1))),
	t(nested, (nest(60000, G2), sandbox:safe_goal(G2))).
