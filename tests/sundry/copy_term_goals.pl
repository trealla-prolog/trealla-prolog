% copy_term/3 gives the goals of constraints kept on a variable that only other variables' attributes lead to, as clpb
% does, leaves the original constrained and the copy free, and works for a term with no constraints or into itself.

:- initialization(main).
:- use_module(library(clpb)).
:- use_module(library(clpz)).
:- use_module(library(dif)).
:- use_module(library(freeze)).

t(clpb, C-Gs) :- sat(X+Y), copy_term([X,Y], C, Gs).
t(clpb_three, C-Gs) :- sat(X =:= Y*Z), copy_term([X,Y,Z], C, Gs).
t(clpb_one, C-Gs) :- sat(X#Y), copy_term(X, C, Gs), Y = Y.
t(clpb_itself, X-Y-Gs) :- sat(X+Y), copy_term(X-Y, X-Y, Gs), !.
t(clpb_original, L) :- sat(X#Y), copy_term([X,Y], _, _), findall(X-Y, labeling([X,Y]), L).
t(clpb_copy_free, C) :- sat(X+Y), copy_term([X,Y], C, _), C = [0,0].
t(clpb_again, L) :- sat(X+Y), copy_term([X,Y], C, Gs), run(Gs), C = [A,B], findall(A-B, labeling([A,B]), L).
t(clpz, C-Gs) :- X in 1..9, X #> 3, copy_term(X, C, Gs).
t(dif_freeze, C-Gs) :- dif(X, Y), freeze(Z, true), copy_term(f(X,Y,Z), C, Gs).
t(plain, C-Gs) :- copy_term(f(X,_,X), C, Gs).
t(ground, C-Gs) :- copy_term(f(a), C, Gs).

run([]).
run([G|Gs]) :- call(G), run(Gs).

main :-
	(	clause_name(Name),
		( t(Name, R) -> true ; R = no ),
		copy_term_nat(R, R1),
		numbervars(R1, 0, _),
		write(Name), write(': '), write_term(R1, [quoted(true),numbervars(true)]), nl,
		fail
	;	true
	).

clause_name(N) :-
	member(N, [clpb,clpb_three,clpb_one,clpb_itself,clpb_original,clpb_copy_free,clpb_again,clpz,dif_freeze,plain,ground]).
