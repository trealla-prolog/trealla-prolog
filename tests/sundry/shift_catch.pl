% A catch/3 that a shift/1 is inside the goal of goes with the continuation, round what is left of that goal, as in SWI: it
% was lost, so a ball thrown there went past it. The catch/3 left behind takes no ball from then on unless its goal is
% backtracked into: it took one thrown after it.
% In bound_before the ball undoes what was bound since the shift only, as in SWI.
% Results match SWI but for ball_bound and ball_late (there bindings made since catch/3 was called aren't undone before the
% ball is matched) and X unbound in cut's second line.

:- use_module(library(tabling)).
:- use_module(library(lists)).
:- initialization(main).
:- dynamic(t/1).

% How says whether what the goal left to backtrack into, its catch/3 too, is still there when the continuation is called

run(How, G) :- first(How, reset(G, Ball, Cont)), resume(How, Ball, Cont).

first(all, G) :- call(G).
first(once, G) :- once(G).

resume(_, _, Cont) :- Cont == none, !.
resume(How, Ball, cont(C)) :- out(shift(Ball)), run(How, C).

out(X) :- write(X), write(' ').
q(X) :- member(X, [1,2,3]).

% What is left of the goal, compiled into the clause or only known at run time

t(goal) :- catch((shift(a), out(goes_on), throw(b)), b, out(caught)), out(rest).
t(called) :- inside, out(rest).
t(run_time) :- G = (shift(a), throw(b)), catch(G, b, out(caught)).
t(no_ball) :- catch((shift(a), out(goes_on)), _, out(wrong)), out(rest).
t(answers) :- catch((shift(a), q(X), ( X =:= 3 -> throw(b(X)) ; true )), b(Y), X = c(Y)), out(X).
t(other_ball) :- catch((shift(a), throw(b)), c, out(wrong)).
t(ball_bound) :- B = b(_), catch((shift(a), B = b(1), throw(b(2))), B, out(caught(B))).
t(ball_late) :- catch((shift(a), B = 1, throw(b(2))), b(B), out(caught(B))).
t(bound_before) :- catch((X = 1, shift(a), X = 1, Y = 2, throw(b)), b, ( out(X), ( var(Y) -> out(unbound) ; out(Y) ) )).
t(error) :- catch((shift(a), atom_length(_, _)), error(E, _), out(E)).

% More than one

t(outer) :- catch(catch((shift(a), throw(c)), b, out(wrong)), c, out(outer)), out(rest).
t(rethrown) :- catch(catch((shift(a), throw(b)), b, throw(c)), c, out(outer)), out(rest).
t(twice) :- catch((shift(a), shift(b), throw(b)), b, out(caught)).
t(in_turn) :- catch((shift(a), out(one)), _, out(wrong)), catch((shift(b), throw(u)), u, out(second)).
t(recovery) :- catch(throw(b), b, (shift(a), throw(b))).
t(recovery_within) :- catch(catch(throw(b), b, (shift(a), throw(c))), c, out(outer)).

% One the shift has left, or never was inside of

t(left) :- catch((shift(a), out(goes_on)), b, out(wrong)), throw(b).
t(before) :- catch(true, _, true), shift(a), throw(b).
t(left_choices) :- catch((q(X), shift(X)), b, out(wrong)), out(X), X >= 2, throw(b).

% One backtracked into takes them again

t(back) :- catch((q(X), ( X =:= 1 -> shift(a) ; true ), ( X =:= 2 -> throw(b(X)) ; true )), b(Y), X = c(Y)), out(X).
t(back_twice) :- catch((q(X), shift(X), ( X =:= 2 -> throw(b(X)) ; true )), b(Y), X = c(Y)), out(X).

% A cut in the goal is local to it

t(cut) :- catch((shift(a), q(X), !), _, true), out(X).
t(cut_back) :- catch((shift(a), q(X), out(X), X >= 2, !), _, true), out(rest).

% The goal, Recovery and what follows each go on in their own module

t(module) :- shift_catch_m:both(1), here(2).
t(module_ball) :- shift_catch_m:both(3), here(4).
t(module_goal) :- catch(shift_catch_m:(shift(a), here(1), throw(b)), b, here(2)), here(3).
t(module_catch) :- shift_catch_m:catch((shift(a), here(1), throw(b)), b, here(2)), here(3).
t(module_outer) :- catch((shift_catch_m:both(1), here(2), throw(b)), b, here(3)), here(4).

inside :- catch(deeper, E, out(caught(E))).
deeper :- deepest, out(deeper), throw(z).
deepest :- shift(a), out(deepest).

here(X) :- out(user(X)).

add_module :-
	shift_catch_m:assertz((here(X) :- user:out(m(X)))),
	shift_catch_m:assertz((throws(X) :- here(X), ( X =:= 3 -> throw(three) ; true ))),
	shift_catch_m:assertz((both(X) :- catch((shift(a), throws(X)), E, here(E)), here(after))).

% A tabled call that has to wait goes on inside its catch/3 too

:- table ta/1, tb/1, tc/1, td/1, te/1.

ta(X) :- catch((ta(Y), Y < 5, X is Y+1, ( X =:= 4 -> throw(four) ; true )), four, X = 10).
ta(1).

tb(X) :- catch(tb(Y), _, Y = 7), Y < 3, X is Y+1, ( X =:= 3 -> throw(three) ; true ).
tb(1).

tc(X) :- catch((td(Y), X is Y+1, ( X > 4 -> throw(big(X)) ; true )), big(Z), X = big(Z)).
tc(1).
td(X) :- tc(X), integer(X).

te(X) :- catch(catch((te(Y), integer(Y), ( Y =:= 2 -> throw(in) ; X is Y+1 )), in, throw(out)), out, X = done).
te(1).

% A long goal with a shift each time round, in one catch/3 and in one each

count(0) :- !, throw(done).
count(N) :- shift(next), N1 is N-1, count(N1).

nest(0) :- !, throw(done(0)).
nest(N) :- shift(next), N1 is N-1, catch(nest(N1), done(D), ( D1 is D+1, throw(done(D1)) )).

quiet(G) :- reset(G, _, Cont), ( Cont = cont(C) -> quiet(C) ; true ).

show(Name, G) :-
	write(Name), write(': '),
	(	catch((G, out(yes), fail), E, out(thrown(E))) -> true ; true ),
	nl.

main :-
	add_module,
	forall(clause(t(N), _), ( show(N, run(all, t(N))), show('  once', run(once, t(N))) )),
	forall(
		member(N-X-G, [ta-X-ta(X), tb-X-tb(X), tc-X-tc(X), td-X-td(X), te-X-te(X)]),
		(	catch(findall(X, G, L0), E, L0 = [raised(E)]), sort(L0, L), write(N-L), nl )
	),
	show(count, quiet(catch(count(100000), done, out(caught)))),
	show(nest, quiet(catch(nest(300), done(D), out(caught(D))))).
