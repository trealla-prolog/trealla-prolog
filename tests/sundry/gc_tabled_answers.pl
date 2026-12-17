% A completed table's answers are copied out for each call and held till backtracking; a collection frees those
% nothing refers to, so a deterministic loop over a tabled predicate runs in flat memory. One still bound stays.

:- initialization(main).
:- use_module(library(tabling)).

:- table p/1.
p(f(a, g(b, [1, 2, 3]))).
p(f(c, g(d, [4, 5, 6]))).

:- table q/2.
q(X, Y) :- p(f(X, Y)).

loop(0) :- !.
loop(N) :- p(f(a, X)), X = g(_, _), N1 is N-1, loop(N1).

t(bound) :- p(f(a, T)), garbage_collect, loop(1000), garbage_collect, T == g(b, [1, 2, 3]).
t(interior) :- q(c, T), arg(2, T, L), garbage_collect, loop(1000), garbage_collect, L == [4, 5, 6].
t(all) :- loop(10), garbage_collect, findall(X, p(X), Xs), length(Xs, 2).
t(memory) :- loop(10), statistics(garbage_collection, [_, B0|_]), loop(300000),
	statistics(garbage_collection, [_, B1|_]), B1 - B0 > 300000*200.

main :-
	forall(member(T, [bound, interior, all, memory]),
		(catch(t(T), E, (print_message(error, E), fail)) -> writeln(T-ok) ; writeln(T-failed))).
