% when/2 runs its goal once, however many of its variables one unification binds, and two alike each run theirs: a goal
% ran once for each variable, and one of two alike was lost. SWI prints the same.

:- initialization(main).
:- use_module(library(when)).
:- use_module(library(freeze)).
:- use_module(library(lists)).
:- dynamic(n/1).

g(T) :- assertz(n(T)).

t(or_alias, (when((nonvar(X);nonvar(Y)), g(1)), X=Y, X=1)).
t(or_both, (when((nonvar(X);nonvar(Y)), g(1)), X=1, Y=2)).
t(or_atonce, (when((nonvar(X);nonvar(Y)), g(1)), f(X,Y)=f(1,2))).
t(or_same, (when((nonvar(X);nonvar(X)), g(1)), X=1)).
t(or_ground, (when((ground(X);nonvar(X)), g(1)), X=1)).
t(or3, (when((nonvar(X);nonvar(Y);nonvar(Z)), g(1)), X=Y, Y=Z, Z=1)).
t(ground_alias, (when(ground(X+Y), g(1)), X=Y, X=1)).
t(ground_atonce, (when(ground(X+Y), g(1)), f(X,Y)=f(1,2))).
t(ground_seq, (when(ground(X+Y), g(1)), X=1, Y=2)).
t(ground_same, (when(ground(X+X), g(1)), X=1)).
t(ground_deep, (when(ground(X+Y), g(1)), X=f(Y), Y=1)).
t(ground_deep2, (when(ground(X), g(1)), X=f(A,B), A=B, B=1)).
t(ground3, (when(ground(f(X,Y,Z)), g(1)), X=Y, Y=Z, Z=1)).
t(and_alias, (when((nonvar(X),nonvar(Y)), g(1)), X=Y, X=1)).
t(and_atonce, (when((nonvar(X),nonvar(Y)), g(1)), f(X,Y)=f(1,2))).
t(nonvar_alias, (when(nonvar(X), g(1)), X=Y, Y=1)).
t(order_alias, (when(nonvar(X), g(a)), when(nonvar(Y), g(b)), X=Y, X=1)).
t(order_atonce, (when(nonvar(X), g(a)), when(nonvar(Y), g(b)), f(X,Y)=f(1,2))).
t(now, (when(nonvar(a), g(1)))).
t(or_now, (when((nonvar(a);nonvar(_)), g(1)))).
t(fail_goal, (when(nonvar(X), fail), X=1)).
t(undo, (when((nonvar(X);nonvar(Y)), g(1)), (X=1, fail ; Y=2))).
t(or_undo2, (when((nonvar(X);nonvar(Y)), g(1)), ((X=Y, X=1, fail) ; X=Y, Y=2))).
t(or_choices, (when((nonvar(X);nonvar(Y)), (g(1);g(2))), X=Y, X=1, fail)).
t(chain, (when(nonvar(X), (g(1),Y=1)), when(nonvar(Y), g(2)), X=1)).
t(or_selfbind, (when((nonvar(X);nonvar(Y)), (g(1),Y=1)), X=1)).
t(err_var, (when(_, g(1)))).
t(err_cond, (when(foo, g(1)))).
t(err_goal, (when(nonvar(X), 1), X=1)).
t(err_unbound_goal, (when(nonvar(_), _))).
t(same_twice, (when(nonvar(X), g(1)), when(nonvar(X), g(1)), X=1)).
t(ident_seq, (when(ground(X+Y), g(1)), when(ground(X+Y), g(1)), X=1, Y=2)).
t(ident_alias, (when(ground(X+Y), g(1)), when(ground(X+Y), g(1)), X=Y, Y=2)).
t(ident_or, (when((nonvar(X);nonvar(Y)), g(1)), when((nonvar(X);nonvar(Y)), g(1)), X=2, Y=2)).
t(resid, (when((nonvar(X);nonvar(Y)), g(1)), copy_term(X+Y,_,Gs), length(Gs,N), g(N))).
t(resid_alias, (when((nonvar(X);nonvar(Y)), g(1)), X=Y, copy_term(X+Y,_,Gs), length(Gs,N), g(N))).
t(resid_done, (when((nonvar(X);nonvar(Y)), g(1)), X=1, copy_term(X+Y,_,Gs), length(Gs,N), g(N))).
t(resid_partial, (when(ground(X+Y), g(1)), X=f(Z), copy_term(Z+Y,_,Gs), length(Gs,N), g(N))).
t(copy, (when(nonvar(X), g(X)), copy_term(X,Z,Gs), maplist(call,Gs), Z=5, X=6)).
t(nested, (when(nonvar(X), when(nonvar(Y), g(1))), X=Y, X=1)).
t(goal_var, (when(nonvar(X), g(Y)), Y=3, X=1)).
t(cut, (when(nonvar(X), (g(1),!;g(2))), X=1)).
t(bind_in_goal, (when((nonvar(X);nonvar(Y);nonvar(Z)), (g(1),Y=1,Z=1)), X=1)).
t(freeze_mix, (freeze(X,g(f)), when((nonvar(X);nonvar(Y)), g(w)), X=Y, X=1)).

main :-
	(	t(Name, G),
		retractall(n(_)),
		catch((G -> R = yes ; R = no), error(E, _), R = E),
		findall(T, n(T), Ts),
		writeq(Name), write(': '), writeq(R), write(' '), writeq(Ts), nl,
		fail
	;	true
	).
