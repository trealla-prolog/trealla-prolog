% A goal kept as data, in a fact of user's here, means what its name does in the module it is run in, as in SWI: each of
% these ran user's here/1, or took a clause of user's f/1, though told to use module mm, which has its own.
% Results match SWI but for clause-qualified, where its clause/2 leaves out the user: of a clause of user's.

:- use_module(library(lists)).
:- use_module(library(freeze)).
:- initialization(main).
:- dynamic([goal/2, rule/1, f/1]).

here(X) :- write(user(X)), write(' ').
here(X, Y) :- write(user(X,Y)), write(' ').
only_user(X) :- write(only_user(X)), write(' ').
f(user).

add_module :-
	mm:assertz((here(X) :- write(mm(X)), write(' '))),
	mm:assertz((here(X, Y) :- write(mm(X,Y)), write(' '))),
	mm:assertz((member(X, _) :- X = mine)),
	mm:assertz(f(mm)).

goal(goal, here(1)).
goal(conj, (true, here(1))).
goal(nested, ( true -> \+ \+ here(1) ; here(2) )).
goal(catch, catch(call(here(1)), _, here(2))).
goal(call_n, call(here(1), 2)).
goal(forall, forall(here(1), here(2))).
goal(findall, findall(_, here(1), _)).
goal(inherited, only_user(1)).
goal(qualified, user:here(1)).

run(plain, G) :- mm:G.
run(call, G) :- call(mm:G).
run(call_2, G) :- call(mm:call, G).
run(once, G) :- once(mm:G).
run(ignore, G) :- ignore(mm:G).
run(not, G) :- \+ \+ mm:G.
run(catch, G) :- catch(mm:G, _, true).
run(findall, G) :- findall(x, mm:G, _).
run(forall, G) :- forall(mm:G, true).
run(conj, G) :- call((true, mm:G)).
run(if, G) :- call((mm:G -> true ; true)).
run(both, G) :- mm:(G, G).
run(freeze, G) :- freeze(V, mm:G), V = 1.
run(cleanup, G) :- call_cleanup(mm:G, true).
run(copied, G) :- copy_term(G, G2), call(mm:G2).
run(kept, G) :- nb_setval(kept_goal, G), nb_getval(kept_goal, G2), call(mm:G2).
run(thread, G) :- thread_create(mm:G, T, []), thread_join(T, _).
run(assertz, G) :- mm:assertz((r1 :- G)), mm:r1, mm:retract((r1 :- _)).
run(asserta, G) :- asserta(mm:(r2 :- G)), mm:r2, mm:retract((r2 :- _)).
run(clause, G) :- assertz((r3 :- G)), clause(r3, B), mm:assertz((r4 :- B)), mm:r4, retract((r3 :- _)), mm:retract((r4 :- _)).

rule((m1(X) :- member(X, [1,2]))).
rule((m2(X) :- findall(Y, member(Y, [1,2]), X))).
rule((m3(X) :- here(X), here(X, X))).
rule((m4(X) :- once(here(X)), ( here(1), \+ here(2) -> true ; \+ fail, call(here(3)) ), forall(member(Y, _), here(Y)))).

% Goals of the database's, told the module round them and not in them

db_goal(f(_)).
change(retract, G) :- mm:retract(G).
change(clause, G) :- mm:clause(G, true).
change(retractall, G) :- mm:retractall(G).

how(K) :-
	member(K, [plain,call,call_2,once,ignore,not,catch,findall,forall,conj,if,both,freeze,cleanup,copied,kept,
		assertz,asserta,clause]).
how(thread) :- current_prolog_flag(threads, true).
how(thread) :- \+ current_prolog_flag(threads, true), write_same_as_thread.

write_same_as_thread :-
	forall(goal(N, G), ( write(thread-N), write(': '), mm:G, nl )), fail.

% A list made at run time in such a rule: its cells name no predicate, and looking for one crashed

list_rule :-
	sort([[x,y],[a,b]], L),
	mm:assertz((m5(X) :- X = L, here(L))), mm:m5(X), write(X), nl.

main :-
	add_module,
	forall(
		( how(K), goal(N, G) ),
		( write(K-N), write(': '), ( catch(run(K, G), E, write(E)) -> true ; write(failed) ), nl )
	),
	forall(rule(C), mm:assertz(C)),
	forall(member(G, [m1(X), m2(X)]), ( findall(X, mm:G, L), write(L), nl )),
	mm:m3(3), nl,
	mm:m4(4), nl,
	list_rule,
	forall(
		member(K, [clause, retract, retractall]),
		(	db_goal(G), ( change(K, G) -> true ; true ), mm:assertz(f(K)),
			findall(X, f(X), L1), findall(X, mm:f(X), L2), write(K-L1-L2), nl )
	).
