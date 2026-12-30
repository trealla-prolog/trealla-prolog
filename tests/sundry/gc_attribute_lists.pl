% A collection frees the attribute lists put_atts/2 made since the newest choicepoint that nothing holds, rather
% than keeping each till backtracking: a deterministic attribute loop runs in flat memory. One kept only through
% an interior pointer (get_atts/2's value), a goal running from one, and backtracking past one stay right. A list
% grown on one variable is collected too, its old copies counted at their size.

:- initialization(main).
:- use_module(library(atts)).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- attribute foo/1.

put_loop(_, 0) :- !.
put_loop(X, N) :- put_atts(X, foo(f(N, g(N)))), N1 is N-1, put_loop(X, N1).

grow_loop(_, 0) :- !.
grow_loop(X, N) :- get_atts(X, foo(L)), put_atts(X, foo([N|L])), N1 is N-1, grow_loop(X, N1).

dif_loop(0) :- !.
dif_loop(N) :- dif(X, a), X = b, N1 is N-1, dif_loop(N1).

t(interior) :- put_atts(X, foo(f(a, g(b)))), get_atts(X, foo(T)), put_atts(X, foo(other)), garbage_collect,
	T == f(a, g(b)), get_atts(X, foo(other)).
t(goal) :- freeze(X, (garbage_collect, Y = f(Z), garbage_collect, Z = 1, Y == f(1))), X = 1.
t(backtrack) :- put_atts(X, foo(1)), (put_atts(X, foo(2)), garbage_collect, fail ; garbage_collect),
	get_atts(X, foo(V)), V == 1.
t(cut) :- put_atts(X, foo(1)), (member(_, [a, b]), put_atts(X, foo(2)), ! ; true), garbage_collect,
	get_atts(X, foo(V)), V == 2.
t(loop) :- put_loop(X, 1000), garbage_collect, get_atts(X, foo(f(1, g(1)))).
t(residue) :- put_loop(X, 1000), garbage_collect, '$list_attributed'(0, Vs), length(Vs, N), N < 100, sort(Vs, [Y]), Y == X.
t(residue_vars) :- call_residue_vars((put_loop(X, 1000), garbage_collect), Vs), Vs == [X].
t(dif) :- dif(X, Y), garbage_collect, X = a, garbage_collect, \+ Y = a, Y = b.
t(dif_loop) :- dif_loop(1000), garbage_collect.
t(copy) :- put_loop(X, 100), garbage_collect, copy_term(X, Y, Gs), garbage_collect, var(Y), Gs = [user:put_atts(_, foo(f(1, g(1))))].
t(memory) :- put_loop(_, 10), statistics(garbage_collection, [_, B0|_]), put_loop(_, 300000),
	statistics(garbage_collection, [_, B1|_]), B1 - B0 > 300000*100.
t(growing) :- put_atts(X, foo([])), statistics(garbage_collection, [_, B0|_]), grow_loop(X, 3000),
	statistics(garbage_collection, [_, B1|_]), B1 - B0 > 3000*3000*10, get_atts(X, foo(L)), length(L, 3000).

main :-
	forall(member(T, [interior, goal, backtrack, cut, loop, residue, residue_vars, dif, dif_loop, copy, memory, growing]),
		(catch(t(T), E, (print_message(error, E), fail)) -> writeln(T-ok) ; writeln(T-failed))).
