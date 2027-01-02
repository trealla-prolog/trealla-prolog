% A goal with a variable in it is converted to a body when it is called, by when the variable is what it is bound to (ISO
% 7.8.3, 7.6.2): a ! there cuts as if written there, and an if-then left of a ; is an if-then-else. It ran as a goal of its
% own. ISO has the first two as examples. A clause's own variable goals, and those bound in the goal, are still calls.

:- use_module(library(lists)).
:- use_module(library(dcgs)).
:- use_module(library(iso_ext)).
:- use_module(library(aggregate)).
:- use_module(library(freeze)).
:- use_module(library(when)).
:- use_module(library(time)).
:- initialization(main).

a(1). a(2).
q(1). q(2). q(3).

% Constructs: each of G's in turn

c(call, G, Z) :- call((q(Z), G)).
c(then, G, Z) :- call((q(Z), G, Z > 1)).
c(or, G, Z) :- call(( q(Z), G ; Z = 9 )).
c(if, G, Z) :- call(( q(Z), ( Z > 1 -> G ; true ) )).
c(if_cond, G, Z) :- call(( ( q(Z), G, Z > 1 -> true ; Z = no ) )).
c(soft, G, Z) :- call(( q(Z) *-> G ; true )).
c(else, G, Z) :- call(( G ; Z = else )).
c(not_in, G, Z) :- call(( \+ (q(Y), G, Y > 1), Z = not ; Z = other )).
c(module, G, Z) :- call(user:(q(Z), G)).
c(module_goal, G, Z) :- call((q(Z), user:G)).
c(call_in, G, Z) :- call((q(Z), call(G))).
c(call_in_2, G, Z) :- call((q(Z), call((q(_), G)))).
c(bound_in, G, Z) :- call((q(Z), H = G, H)).
c(twice, G, Z) :- call((q(Z), G, q(_), G)).
c(once, G, Z) :- once((q(Z), G, Z > 1)).
c(ignore, G, Z) :- ignore((q(Z), G, Z > 1)).
c(catch, G, Z) :- catch((q(Z), G), _, true).
c(recovery, G, Z) :- catch(throw(a), _, (q(Z), G)).
c(not, G, Z) :- ( \+ (q(Y), G, Y > 1) -> Z = holds ; Z = fails ).
c(forall, G, Z) :- ( forall((q(Y), G), Y < 2) -> Z = yes ; Z = no ).
c(forall_2, G, Z) :- ( forall(q(_), (q(Y), G, Y > 1)) -> Z = yes ; Z = no ).
c(call_3, G, Z) :- call(',', q(Z), G).
c(call_2, G, Z) :- call(','(q(Z)), G).
c(clause, G, Z) :- q(Z), G.
c(clause_if, G, Z) :- ( q(Z), G, Z > 1 -> true ; Z = no ).
c(clause_or, G, Z) :- ( G ; Z = else ).
c(reset, G, Z) :- reset((q(Z), G), _, _).
c(findall, G, L) :- findall(Z, (q(Z), G), L).
c(bagof, G, L) :- bagof(Z, (q(Z), G), L).
c(setof, G, L) :- setof(Z, (q(Z), G), L).
c(findall_4, G, L) :- findall(Z, (q(Z), G), L, []).
c(findnsols, G, L) :- findnsols(9, Z, (q(Z), G), L), !.
c(count, G, N) :- aggregate_all(count, (q(_), G), N).
c(cleanup, G, Z) :- call_cleanup((q(Z), G), true).
c(cleanup_2, G, Z) :- setup_call_cleanup((q(Y), G, Y > 1 ; true), q(Z), true).
c(nth, G, Z) :- call_nth((q(Z), G), _).
c(nth_2, G, Z) :- ( call_nth((q(Z), G), 2) -> true ; Z = none ).
c(limit, G, Z) :- limit(5, (q(Z), G)).
c(offset, G, Z) :- offset(0, (q(Z), G)).
c(time_limit, G, Z) :- call_with_time_limit(10, (q(Z), G, Z > 1)).
c(freeze, G, Z) :- freeze(X, (q(Z), G)), X = 1.
c(when, G, Z) :- when(ground(X), (q(Z), G)), X = 1.
c(phrase, G, Z) :- phrase({q(Z), G}, []).
c(phrase_2, G, Z) :- phrase(({q(Z)}, {G}), []).
c(as_term, G, Z) :- H = ( q(Z), G, Z > 1 -> true ; Z = no ), once(H).

g(cut, !).
g(conj, (true, !)).
g(then, ( true -> ! ; true )).
g(cond, ( ! -> true ; true )).
g(if, ( true -> true )).
g(if_no, ( fail -> true )).

names([call, then, or, if, if_cond, soft, else, not_in, module, module_goal, call_in, call_in_2, bound_in, twice,
	once, ignore, catch, recovery, not, forall, forall_2, call_3, call_2, clause, clause_if, clause_or, reset, findall,
	bagof, setof, findall_4, findnsols, count, cleanup, cleanup_2, nth, nth_2, limit, offset, time_limit, freeze, when,
	phrase, phrase_2, as_term]).

cases :- names(Ns), member(N, Ns), write(N), write(':'), a_goal(N), fail.
cases.

a_goal(N) :- ( g(K, G), write(' '), write(K), write('='), findall(Z1, (catch(c(N, G, Z), error(E, _), Z = E), ( var(Z) -> Z1 = u ; Z1 = Z )), L), write(L), fail ; nl ).

e(G) :- catch(( G -> true ; write(no) ), error(E, _), print(E)), nl.

e(1, G) :- G = (q(_), G), call((q(_), G)).
e(2, G) :- G = (!, 1), call((write(a), G)).
e(3, G) :- G = (!, _), call((write(a), G)).
e(4, G) :- G = !, once((fail, G, 1)).
e(5, G) :- G = foo(1), call((write(a), G)).
e(6, G) :- catch(throw((a, G)), (a, B), true), ( var(B) -> write(as_thrown) ; write(B) ).
e(7, G) :- shown((a, G)), shown(( G -> a ; b )).
e(8, G) :- G = (true, true), findnsols(9, Z, (q(Z), G), L), write(L).
e(9, G) :- A = (q(Z), B), B = (C, true), C = (true -> G ; fail), G = !, findall(Z, call((A, true)), L), write(L).

:- meta_predicate(shown(0)).
shown(G) :- \+ \+ ( numbervars(G, 0, _), print(G), write(' ') ).

% A ! in the body of a phrase/2,3 that is expanded stays in it

p(1) :- phrase({q(Z), !}, []), write(Z), fail.
p(1) :- write(' next clause'), nl.
p(2) :- member(X, [a,b]), phrase(({q(Z)}, !, []), []), write(X-Z), write(' '), fail.
p(2) :- write('next clause'), nl.

main :-
	findall(Z-X, ( Z = !, call(( Z = !, a(X), Z )) ), L1), write(L1), nl,
	findall(Z-X, call(( Z = !, a(X), Z )), L2), write(L2), nl,
	cases,
	( between(1, 9, N), write(N), write(': '), e(e(N, _)), fail ; true ),
	p(1), p(2).
