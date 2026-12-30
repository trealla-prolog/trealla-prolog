% Files that share multifile predicates, static and dynamic, some of another module, written anew at random and loaded
% again, unloaded, and added to and taken from by hand, against a model: a file's clauses take the place its old ones had
% in a predicate, or go last, and all others stay. Half the time it happens to a predicate as it is run, whose answers must be
% the old ones. A failure prints its seed, the step, what was done, the predicate, what it gave and what it should have.

:- use_module(library(lists)).
:- initialization(main).

rnd(N, X) :- b_getval(seed, S0), S is (S0*1103515245 + 12345) mod 2147483648, b_setval(seed, S), X is (S >> 8) mod N.
pick(L, X) :- length(L, N), rnd(N, I), nth0(I, L, X).
new(K) :- b_getval(num, K0), K is K0+1, b_setval(num, K).

file(a). file(b). file(c). file(m).
path(F, P) :- atomic_list_concat(['tmp_rfz_', F, '.pl'], P).

shared(user:rfz_s1, static). shared(user:rfz_s2, static). shared(user:rfz_d1, dynamic). shared(user:rfz_d2, dynamic).
shared(rfz_x:rfz_s3, static). shared(rfz_x:rfz_d3, dynamic).

own(m, rfz_m:rfz_own) :- !.
own(F, user:N) :- atomic_list_concat([rfz_own_, F], N).

preds(Ps) :- findall(P, shared(P, _), Ps0), findall(P, ( file(F), own(F, P) ), Ps1), append(Ps0, Ps1, Ps).

% A clause is c(File, Values, fact or rule), of File [] if asserted

clauses(0, _, []) :- !.
clauses(N, F, [C|Cs]) :-
	rnd(4, R), new(A),
	(	R < 2 -> C = c(F, [A], fact)
	;	R =:= 2 -> C = c(F, [A], rule)
	;	new(B), C = c(F, [A,B], rule)
	),
	N1 is N-1, clauses(N1, F, Cs).

contents(F, New) :-
	findall(P, shared(P, _), Ps0), rnd(6, R), rotate(R, Ps0, Ps), own(F, O),
	contents([O|Ps], F, New).

rotate(0, L, L) :- !.
rotate(N, [X|Xs], L) :- append(Xs, [X], L1), N1 is N-1, rotate(N1, L1, L).

contents([], _, []).
contents([P|Ps], F, [P-Cs|New]) :- pick([0,0,1,1,2,3], N), clauses(N, F, Cs), contents(Ps, F, New).

write_file(F, New) :-
	path(F, Path), open(Path, write, S),
	( F == m -> write(S, ':- module(rfz_m, []).\n') ; true ),
	forall(shared(P, K), ( format(S, ":- multifile(~q/1).~n", [P]), ( K == (dynamic) -> format(S, ":- dynamic(~q/1).~n", [P]) ; true ) )),
	forall(( member(P-Cs, New), member(c(_, Vs, K), Cs) ), write_clause(S, F, P, Vs, K)),
	close(S).

write_clause(S, F, M:N, Vs, K) :-
	( ( F == m -> M == rfz_m ; M == user ) -> H = N ; H = M:N ),
	(	K == fact -> Vs = [A], format(S, "~q(~w).~n", [H,A])
	;	Vs = [A] -> format(S, "~q(X) :- X = ~w.~n", [H,A])
	;	Vs = [A,B], format(S, "~q(X) :- ( X = ~w ; X = ~w ), true.~n", [H,A,B])
	).

% The model, a list of Pred-Clauses

take(_, _, [], []).
take(F, New, [P-Cs0|Db0], [P-Cs|Db]) :-
	( memberchk(P-Cs1, New) -> true ; Cs1 = [] ),
	(	append(Before, [c(F,_,_)|After0], Cs0) -> others(After0, F, After), append(Cs1, After, Cs2), append(Before, Cs2, Cs)
	;	append(Cs0, Cs1, Cs)
	),
	take(F, New, Db0, Db).

others([], _, []).
others([C|Cs0], F, Cs) :- ( C = c(F,_,_) -> Cs = Cs1 ; Cs = [C|Cs1] ), others(Cs0, F, Cs1).

change(P, Cs0, Cs, [P-Cs0|Db], [P-Cs|Db]) :- !.
change(P, Cs0, Cs, [X|Db0], [X|Db]) :- change(P, Cs0, Cs, Db0, Db).

% step(+Kind, +Db0, -Db, -Goal)

step(load, Db0, Db, consult(Path)) :- findall(F, file(F), Fs), pick(Fs, F), contents(F, New), write_file(F, New), path(F, Path), take(F, New, Db0, Db).
step(unload, Db0, Db, unload_file(Path)) :- findall(F, file(F), Fs), pick(Fs, F), path(F, Path), take(F, [], Db0, Db).
step(assertz, Db0, Db, assertz(M:C)) :- dyn(M:N), new(A), C =.. [N,A], change(M:N, Cs0, Cs, Db0, Db), append(Cs0, [c([],[A],fact)], Cs).
step(asserta, Db0, Db, asserta(M:C)) :- dyn(M:N), new(A), C =.. [N,A], change(M:N, Cs0, [c([],[A],fact)|Cs0], Db0, Db).
step(retract, Db0, Db, G) :-
	dyn(M:N), change(M:N, Cs0, Cs, Db0, Db), findall(A, member(c(_,[A],fact), Cs0), As),
	( As == [] -> Cs = Cs0, G = true ; pick(As, A), C =.. [N,A], G = retract(M:C), once(select(c(_,[A],fact), Cs0, Cs)) ).

dyn(P) :- findall(P1, shared(P1, dynamic), Ps), pick(Ps, P).

given(M:N, L) :- G =.. [N,X], catch(findall(X, M:G, L), error(existence_error(_, _), _), L = []).
model(P, Db, L) :- memberchk(P-Cs, Db), findall(V, ( member(c(_, Vs, _), Cs), member(V, Vs) ), L).

% Do, after the predicate's first answer, if it has one

given_during(M:N, Do, L) :-
	G =.. [N,X], nb_setval(todo, yes),
	catch(findall(X, ( M:G, once_now(Do) ), L), error(existence_error(_, _), _), L = []),
	once_now(Do).

once_now(Do) :- ( nb_getval(todo, yes) -> nb_setval(todo, no), once(Do) ; true ).

check(Seed, Step, Do, P, L, L1) :- ( L == L1 -> true ; writeq(failed(Seed, Step, Do, P, L, L1)), nl ).

steps(0, _, _) :- !.
steps(N, Seed, Db0) :-
	pick([load,load,load,load,load,unload,unload,assertz,assertz,asserta,retract], Kind), step(Kind, Db0, Db, Do), preds(Ps),
	(	rnd(2, 0) -> once(Do)
	;	pick(Ps, P), given_during(P, Do, L), model(P, Db0, L1), check(Seed, N, during(Do), P, L, L1)
	),
	forall(member(P2, Ps), ( given(P2, L2), model(P2, Db, L3), check(Seed, N, Do, P2, L2, L3) )),
	N1 is N-1, steps(N1, Seed, Db).

run(Seed) :-
	b_setval(seed, Seed), b_setval(num, 0),
	forall(file(F), ( path(F, Path), write_file(F, []), consult(Path), unload_file(Path) )),
	forall(shared(M:N, dynamic), ( G =.. [N,_], retractall(M:G) )),
	preds(Ps), findall(P-[], member(P, Ps), Db),
	steps(25, Seed, Db).

main :-
	forall(between(1, 400, Seed), run(Seed)),
	forall(file(F), ( path(F, Path), delete_file(Path) )),
	write(done), nl.
