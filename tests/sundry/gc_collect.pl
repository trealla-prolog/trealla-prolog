% The global-region collector (docs/gc-design.md), on by default: terms copied to the global heap keep their values,
% sharing, variable order and constraints across collections, b_setval/2 and bb_b_put/2 values keep their variables,
% a directive's collection leaves its caller's alone, garbage_collect/0 asks for one, statistics/0 reports them, and the
% gc flag turns it off.

:- initialization(main).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(lists)).

acc(0, A, A) :- !.
acc(N, A, R) :- N1 is N-1, acc(N1, [f(N,_)|A], R).

loop(0, S, S) :- !.
loop(N, S0, S) :- acc(1000, [], L), length(L, Len), S1 is S0+Len, N1 is N-1, loop(N1, S1, S).

accg(0, A, A) :- !.
accg(N, A, R) :- N1 is N-1, accg(N1, [N|A], R).

shared(0, A, A) :- !.
shared(N, A, R) :- N1 is N-1, shared(N1, [g(X, h(X))|A], R).

mkdifs(0, L, L) :- !.
mkdifs(N, A, R) :- dif(V, N), N1 is N-1, mkdifs(N1, [V|A], R).

mkfreeze(0, L, L) :- !.
mkfreeze(N, A, R) :- freeze(V, V > 0), N1 is N-1, mkfreeze(N1, [V|A], R).

% An escaping variable moves to a global slot: drop leaves thousands of them dead, below whatever is made next.

esc(T) :- T = h(_).

escs(0, A, A) :- !.
escs(N, A, R) :- esc(T), N1 is N-1, escs(N1, [T|A], R).

drop :- escs(5000, [], _).

collected(C) :- statistics(garbage_collection, [C|_]).

check(Name, Goal) :-
	(	catch(Goal, E, (write(Name), write(': '), write(E), nl, fail)) -> R = right ; R = wrong ),
	write(Name), write(': '), write(R), nl.

main :-
	check(flag, current_prolog_flag(gc, true)),
	% First, while this query's store is small enough for its slots to fall among the directive's.
	check(nested, (drop, esc(T14), T14 = h(V14), b_setval(gc_n, f(V14)), load_text(":- drop, drop, drop, garbage_collect, true.", []), b_getval(gc_n, f(W14)), W14 == V14)),
	check(sum, (loop(3000, 0, S), S =:= 3000000)),
	check(collections, (collected(C), C > 0)),
	check(kept, (acc(20000, [], L1), garbage_collect, collected(_), nth1(12345, L1, f(N1, _)), N1 =:= 12345)),
	check(sharing, (shared(5000, [], L2), garbage_collect, collected(_), nth1(2500, L2, g(X2, h(Y2))), X2 == Y2, X2 = a, Y2 == a)),
	check(order, (acc(2000, [], L3), term_variables(L3, Vs3), msort(Vs3, S3), garbage_collect, collected(_), msort(Vs3, T3), S3 == T3)),
	check(dif, (mkdifs(2000, [], L4), garbage_collect, collected(_), nth1(700, L4, V4), \+ V4 = 700, V4 = 701)),
	check(freeze, (mkfreeze(2000, [], L5), garbage_collect, collected(_), \+ (nth1(9, L5, 0)), maplist(=(1), L5))),
	check(residue, (call_residue_vars((mkdifs(50, [], _), garbage_collect, collected(_)), Vs6), length(Vs6, 50))),
	check(b_setval, (acc(3000, [], L7), b_setval(k, L7), garbage_collect, collected(_), b_getval(k, M7), M7 == L7)),
	check(bb_b_put, (drop, esc(T13), T13 = h(V13), bb_b_put(gc_k, f(V13)), drop, drop, garbage_collect, collected(_), bb_get(gc_k, f(W13)), W13 == V13)),
	check(ball, (catch((accg(3000, [], L8), throw(t(L8))), t(B8), true), garbage_collect, collected(_), sum_list(B8, 4501500))),
	check(statistics, (with_output_to(string(S11), statistics), sub_string(S11, _, _, _, "% Garbage collections "))),
	check(off, (set_prolog_flag(gc, false), collected(C9), loop(2000, 0, _), collected(C10), C9 == C10)),
	check(statistics_off, (with_output_to(string(S12), statistics), sub_string(S12, _, _, _, "% Garbage collection off"))).
