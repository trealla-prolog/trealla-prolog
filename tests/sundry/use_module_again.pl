% A module file used again gives what is asked for then, as in SWI-Prolog and as a library did: nothing more was imported.

:- use_module('use_module_again/m', [a/1]).
:- use_module('use_module_again/m', [b/1]).
:- use_module('use_module_again/m', [a/1 as e]).

:- initialization(main).

try(G) :- catch(( call(G, X) -> writeq(X) ; writeq(no) ), error(E, _), writeq(E)), nl.

main :-
	try(a), try(b), try(e), try(c),
	here(D), atom_concat(D, '/use_module_again/m', F), ensure_loaded(F), try(c).

:- dynamic(here/1).
:- prolog_load_context(directory, D), assertz(here(D)).
