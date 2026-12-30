% A file loaded again, or unloaded, takes with it its own clauses only: not another file's of a multifile predicate, nor
% what was asserted, but its M:Clause ones too. The rest stay in place, before or after the file's as they were.

:- initialization(main).
:- multifile(rc_step/1).

load(F) :- atomic_list_concat(['tests/sundry/reload_by_clause/', F], P), consult(P).
unload(F) :- atomic_list_concat(['tests/sundry/reload_by_clause/', F], P), unload_file(P).

all(X, G) :- catch(findall(X, G, L), error(E, _), L = E), write(' '), print(L).

show(What) :-
	write(What), nl,
	all(X, rc_hook(X)), all(X, rc_dyn(X)), all(X, rc_count(X)), nl,
	all(X, rc_m:rc_ext(X)), all(X, rc_m:rc_shared(X)), all(X, rc_exported(X)), all(X, rc_m:rc_from_mod(X)), nl.

% One that has its file loaded again as it runs goes on as it was

rc_again :- load(again).
rc_step(a).

main :-
	load(one), load(two), load(mod), show(loaded),
	load(one), show(one),
	assertz(rc_dyn(last)), asserta(rc_dyn(first)), retract(rc_count(0)), assertz(rc_count(7)),
	load(one), show(one_again), load(two), show(two), load(mod), load(mod), show(mod),
	unload(two), show(without_two), unload(one), show(without_one), load(one), show(one_back),
	unload(mod), show(without_mod),
	load(again), all(X, rc_step(X)), all(X, rc_step(X)), nl.
