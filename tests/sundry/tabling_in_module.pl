% Predicates tabled in a module file. prolog_load_context(module, M) gave library(tabling) its own name there, so a
% lattice/1 or po/1 mode's predicate wasn't found, and tnot/1 was true of a goal with answers that wasn't tabled yet.
% A program can also expand the directive itself, and load the clauses into any module.

:- module(tabling_in_module, []).
:- use_module(library(tabling)).

:- initialization(main).

edge(1, 2).
edge(2, 3).
edge(3, 1).

:- table path/2.
path(X, Y) :- edge(X, Y).
path(X, Y) :- path(X, Z), edge(Z, Y).

:- table best(_, max).
best(X, Y) :- edge(X, Y).
best(X, Y) :- edge(Y, X).

longer(A, B, C) :- atom_length(A, N), atom_length(B, M), ( N >= M -> C = A ; C = B ).
later(A, B) :- A @< B.

:- table word(_, lattice(longer/3)).
word(1, ab).
word(1, abcd).
word(1, abc).

:- table last(_, po(later/2)).
last(1, b).
last(1, c).
last(1, a).

:- table has/1, lacks/1.
has(1).
lacks(X) :- has(X), X > 1.

:- dynamic(made/1).
:- table made/1.
made(1).
made(2).

show(X, G) :- findall(X, G, L0), sort(L0, L), writeq(L), nl.

not(G) :- ( tnot(G) -> writeq(no(G)) ; writeq(yes(G)) ), nl.

expanded(M, Far, Top) :-
	File = 'tmp_tabling_expanded.pl', open(File, write, S),
	A =.. [Far,X,Y], B =.. [Far,X,Z], C =.. [Top,X,Y], Mode =.. [Top,_,max],
	forall(
		member(T, [(:- table Far/2), (:- table Mode), (A :- near(X, Y)), (A :- B, near(Z, Y)), (C :- near(X, Y))]),
		( expand_term(T, Cs0), ( is_list(Cs0) -> Cs = Cs0 ; Cs = [Cs0] ), forall(member(D, Cs), ( writeq(S, D), write(S, '.\n') )) )
	),
	write(S, 'near(1, 2).\nnear(2, 1).\nnear(1, 3).\n'), close(S),
	consult(M:File), delete_file(File), show(X-Y, M:A), show(X-Y, M:C).

:- prolog_load_context(module, M), writeq(M), nl.
:- expanded(tmp_far1, far1, top1).
user:term_expansion(expand(M, Far, Top), []) :- tabling_in_module:expanded(M, Far, Top).
expand(tmp_far3, far3, top3).

main :-
	expanded(tmp_far2, far2, top2),
	show(X-Y, path(X, Y)),
	show(X-Y, best(X, Y)),
	show(X-Y, word(X, Y)),
	show(X-Y, last(X, Y)),
	show(X, ( clause(made(X), B), call(user:B) )),
	not(has(1)), not(has(2)), not(lacks(1)),
	set_prolog_flag(tabling, false),
	show(X, has(X)), not(has(1)), not(has(3)).
