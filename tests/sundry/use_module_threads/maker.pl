:- module(maker, [made/1]).

made(1).

use(D) :-
	atom_concat(D, '/maker', F), use_module(F), atom_concat(D, '/user_of_maker', G), use_module(G),
	user_of_maker:use_maker(X), writeq(used(X)), nl.

:- prolog_load_context(directory, D), ( current_prolog_flag(threads, true) -> thread_create(maker:use(D), T, []), thread_join(T, S) ; use(D), S = true ), writeq(S), nl.
