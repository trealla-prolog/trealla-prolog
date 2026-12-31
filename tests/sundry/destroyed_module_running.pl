% Code still running in a module when it is destroyed goes on in none, not in the next one made, which takes its place.
% What it asserted, declared or imported went in that other, whose predicates it could call too.

:- initialization(main).

% Goal runs in old, after old has been destroyed and new made

t(Goal) :-
	assertz(old:(run :- destroy_module(old), assertz(new:q(1)), assertz(new:(p :- writeq(p_of_new), nl)), Goal)),
	outcome(old:run, R), writeq(Goal), write(' '), writeq(R), nl,
	left.

outcome(G, R) :- catch(( G -> R = true ; R = false ), error(E, _), R = E).

% What new has that wasn't put there

left :-
	forall(( member(F/A, [stray/1, list_to_ord_set/2]), new:current_predicate(F/A), H = F/A ; imported(H) ), ( writeq(left(H)), nl )),
	( new:bb_get(k, V) -> writeq(left(bb(V))), nl ; true ),
	findall(X, new:q(X), L), ( L == [1] -> true ; writeq(q(L)), nl ),
	destroy_module(new).

imported(H) :- H = list_to_ord_set(_, _), predicate_property(new:H, imported_from(_)).

% In another order: a choice made before it was destroyed, a cleanup, an engine

retried :-
	assertz(old:(run :- ( destroy_module(old), assertz(new:q(1)), assertz(new:(p :- writeq(p_of_new), nl)), fail ; assertz(stray(1)) ))),
	outcome(old:run, R), writeq(retried(R)), nl, left.

cleanup :-
	assertz(old:(run :- setup_call_cleanup(true, ( destroy_module(old), assertz(new:q(1)), assertz(new:(p :- writeq(p_of_new), nl)) ), catch(p, error(E, _), ( writeq(E), nl ))))),
	outcome(old:run, R), writeq(cleanup(R)), nl, left.

engine :-
	assertz(old:(run(1) :- true)), assertz(old:(run(X) :- p, X = 2)),
	engine_create(X, old:run(X), E), engine_next(E, A), writeq(A), nl,
	destroy_module(old), assertz(new:q(1)), assertz(new:(p :- writeq(p_of_new), nl)),
	outcome(engine_next(E, B), R), writeq(B-R), nl, engine_destroy(E), left.

% Its place has had all the ids there are for one by the time the engine goes on

many :-
	assertz(old:(run(1) :- true)), assertz(old:(run(X) :- p, X = 2)),
	engine_create(X, old:run(X), E), engine_next(E, _),
	destroy_module(old),
	forall(between(1, 5000, I), in_temporary_module(m, assertz(r(I)), r(I))),
	assertz(new:q(1)), assertz(new:(p :- writeq(p_of_new), nl)),
	outcome(engine_next(E, _), R), writeq(R), nl, engine_destroy(E), left,
	t(assertz(stray(1))).

main :-
	t(true), t(assertz(stray(1))), t(asserta((stray(X) :- X = 1))), t(dynamic(stray/1)), t(thread_local(stray/1)),
	t(use_module(library(ordsets))), t(use_module(library(ordsets), [list_to_ord_set/2])),
	t(load_text("stray(1).", [])), t(ensure_loaded(library(ordsets))), t(abolish(stray/1)), t(abolish(q/1)),
	t(op(700, xfx, ===>)), t(set_prolog_flag(double_quotes, atom)),
	t(p), t(call(p)), t(q(_)), t(retract(q(_))), t(clause(q(_), true)), t(user:atom(a)),
	t(( user:true, assertz(stray(1)) )), t(new:p),
	set_prolog_flag(global_bb, false), t(bb_put(k, 1)), t(bb_b_put(k, 1)),
	retried, cleanup, engine, many.
