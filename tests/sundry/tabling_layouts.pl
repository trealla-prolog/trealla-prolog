% Tables declared apart from their predicate: in another file, for another module, after clauses of it, or of one that is
% dynamic, multifile or thread-local; and the file that tables it loaded again, with a call of it still open, as part of
% a tabled goal, or with the directive gone.

:- use_module(library(tabling)).
:- use_module(library(aggregate)).
:- use_module(library(freeze)).
:- dynamic(tm_version/1).
:- initialization(main).

:- prolog_load_context(directory, D), assertz(here(D)).

version(N) :- retractall(tm_version(_)), assertz(tm_version(N)).

load(M, F0) :- here(D), atomic_list_concat([D, '/tabling_modules/', F0], F), consult(M:F).

show(G) :- catch(findall(G, G, L), error(E, _), L = E), numbervars(L, 0, _), writeq(L), nl.
all(X, G) :- findall(X, G, L0), sort(L0, L), numbervars(L, 0, _), writeq(L), nl.

:- table tm_far:reachable_state_of_all/0.
tm_far:reachable_state_of_all.

:- thread_local(local/1).
:- table local/1.
local(1).
local(X) :- local(Y), Y < 3, X is Y+1.

late(1).
late(X) :- late(Y), Y < 3, X is Y+1.
:- table late/1.
late(8).
:- table late/1 as incremental.

:- table each/2.
each(N, L) :- member(N, [1,3]), version(N), load(user, plain), findall(X, p(X), L).

tm_edge:edge(1).
tm_edge:edge(X) :- tm_edge:edge(Y), Y < 3, X is Y+1.

% user's own of names library(tabling) has, after a tnot/1 that has to wait

:- table odd/1, completion/0.
completion.
variants(x, y).
odd(X) :- member(X, [1,2]), tnot(odd(X)), tnot(completion).
odd(X) :- member(X, [1,2]), tnot(odd(X)), variants(x, y).

main :-
	show(tm_far:reachable_state_of_all),
	all(X, local(X)), assertz(local(7)), abolish_all_tables, all(X, local(X)),
	show(predicate_property(local(_), tabled)),
	all(N, aggregate_all(count, current_table(_, _), N)), all(V, ( freeze(Y, current_table(V, _)), Y = 1 )),
	all(M, predicate_property(M:local(_), tabled)), all(M-P, ( predicate_property(M:local(_), P), P = tabled(_) )),
	load(user, zero), load(user, zero_tabled), show(finished_all_of_them), show(predicate_property(finished_all_of_them, tabled)),
	version(1), load(tm_dyn, dyn), load(tm_dyn, dyn_tabled), all(X, tm_dyn:p(X)),
	( clause(tm_dyn:p(1), true), load(tm_dyn, dyn_tabled), fail ; true ),
	all(X, tm_dyn:p(X)), assertz(tm_dyn:p(3)), abolish_all_tables, all(X, tm_dyn:p(X)), all(X, clause(tm_dyn:p(X), true)),
	load(user, dyn_both), assertz(d(3)), all(X, d(X)), all(C, predicate_property(d(_), number_of_clauses(C))),
	forall(member(Ver, [2,1]),
		( version(Ver), load(user, dyn_both), all(X, d(X)), all(X, clause(d(X), true)), all(P, ( predicate_property(d(_), P), P == tabled )) )),
	abolish(d/1), show(d(_)), assertz(d(5)), all(X, d(X)),
	load(tm_multi, multi_a), load(tm_multi, multi_b), abolish_all_tables, all(X, tm_multi:m(X)),
	all(X, late(X)), all(M, predicate_property(late(_), tabled(M))), all(N-L, each(N, L)), all(X-D, call_delays(odd(X), D)),
	all(M, predicate_property(tm_edge:edge(_), tabled(M))),
	version(1), load(tm_conn, conn), load(tm_conn, conn_tabled), all(X-Y, tm_conn:conn(X, Y)), all(X, tm_edge:edge(X)),
	load(tm_conn, conn), all(X-Y, tm_conn:conn(X, Y)), load(tm_conn, conn_tabled), all(X-Y, tm_conn:conn(X, Y)),
	version(2), load(tm_conn, conn_tabled),
	all(P, ( predicate_property(tm_conn:conn(_,_), P), memberchk(P, [tabled,number_of_clauses(_)]) )),
	load(user, hooked), all(X, hk(X)).
