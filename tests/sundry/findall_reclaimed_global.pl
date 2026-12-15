% A solution queued by findall/3 can name a global slot that backtracking then takes back. A later solution may take
% the same slot and bind it untrailed, so the final copy read that binding into the earlier solution, or followed it
% into a freed global heap page; a bare variable template did so through the copy's root. findnsols/4's chunks kept
% the queued variables themselves, so a chunk shared them between solutions and saw what later goals bound. The
% copies now follow no reference, and each solution gets fresh variables.

:- use_module(library(lists)).
:- use_module(library(aggregate)).
:- use_module(library(freeze)).
:- initialization(main).

k(1, L) :- L = f(_, _).
k(2, L) :- L = f(_, B), B = z.

ch(Q) :- ( Q = [_] ; true ).
h([_|Xs]) :- Xs = [_].

w(X) :- X = f(_).

mk(A) :- A = f(_).
r(1, L) :- mk(A), A = f(L).
r(2, L) :- mk(A), A = f(B), B = z, L = 2.

j(1, L) :- L = f(_).
j(2, _) :- mk(A), A = f(B), B = z, fail.
j(3, L) :- L = 3.

w3(1, X) :- X = f(_, _, _).
w3(2, X) :- X = f(_).
g3(Z) :- Z = f(_, _, _), Z = f(a, b, c).

t(member, Ls) :- findall(L, (member(I, [1,2]), k(I, L)), Ls).
t(between, Ls) :- findall(L, (between(1, 2, I), k(I, L)), Ls).
t(bagof, Ls) :- bagof(L, I^(member(I, [1,2]), k(I, L)), Ls).
t(findnsols, Ls) :- findnsols(5, L, (member(I, [1,2]), k(I, L)), Ls).
t(aggregate_bag, Ls) :- aggregate_all(bag(L), (member(I, [1,2]), k(I, L)), Ls).
t(freed_page, Ls) :- findall(L, (ch(_), h(L)), Ls).
t(freed_page_pair, Ls) :- findall(L-Q, (ch(Q), h(L)), Ls).
t(freed_page_first, A) :- findall(L, (ch(_), h(L)), [[A,_]|_]).
t(bagof_freed, Ls) :- bagof(L, Q^(ch(Q), h(L)), Ls).
t(hooked, Ls) :- findall(L, (freeze(L, true), bagof(K, member(K-_, [1-a,2-b,3-a]), _), length(L, 1)), Ls).
t(outer_global, Ls) :- w(X), findall(X-V, member(V, [1,2]), Ls).
t(outer_global_bound, Ls) :- w(X), findall(X, (X = f(a) ; true), Ls).
t(outer_global_after, X-Ls) :- w(X), findall(X, (X = f(a) ; true), Ls).
t(root_findall, Ls) :- findall(L, (member(I, [1,2]), r(I, L)), Ls).
t(root_bagof, Ls) :- bagof(L, I^(member(I, [1,2]), r(I, L)), Ls).
t(root_setof, Ls) :- setof(L, I^(member(I, [1,2]), r(I, L)), Ls).
t(root_findnsols, Ls) :- findnsols(5, L, (member(I, [1,2]), r(I, L)), Ls).
t(root_aggregate_bag, Ls) :- aggregate_all(bag(L), (member(I, [1,2]), r(I, L)), Ls).
t(chunk_failed_branch, Ls) :- findnsols(2, L, (member(I, [1,2,3]), j(I, L)), Ls), !.
t(chunk_distinct, D) :-
	findnsols(2, X, (member(_, [1,2,3]), w(X)), [f(A),f(B)]), !,
	( A == B -> D = shared ; D = distinct ).
t(chunks_all, Ls) :- findall(L, findnsols(2, X, (member(_, [1,2,3]), w(X)), L), Ls).
t(chunk_later_goal, L1-L2) :-
	findnsols(2, X, (member(I, [1,2]), w3(I, X)), L), !,
	copy_term(L, L1), g3(_), copy_term(L, L2).

main :-
	forall(
		member(N, [member, between, bagof, findnsols, aggregate_bag, freed_page, freed_page_pair, freed_page_first,
			bagof_freed, hooked, outer_global, outer_global_bound, outer_global_after, root_findall, root_bagof,
			root_setof, root_findnsols, root_aggregate_bag, chunk_failed_branch, chunk_distinct, chunks_all,
			chunk_later_goal]),
		(	( catch(t(N, R), E, R = caught(E)) -> true ; R = false ),
			\+ \+ ( numbervars(R, 0, _), write_term(N: R, [numbervars(true)]), nl )
		)).
