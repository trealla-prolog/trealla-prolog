% A thread using a module file or library that another is still reading waits for it, as in SWI-Prolog: it went on, to
% find no such predicate, and a library was read by each thread into a module of its own. Where the other is, or may
% be, waiting for a load of its own it goes on with what there is.

:- initialization(main).

:- dynamic(got/3).
:- dynamic(here/1).

% A thread is given whole names: a relative one is found beside the file being loaded only by the thread loading it

:- prolog_load_context(directory, D), assertz(here(D)).

file(Name, Path) :- here(D), atom_concat(D, '/', D1), atom_concat(D1, Name, Path).

run(Gs) :-
	current_prolog_flag(threads, true), !,
	findall(T, ( member(G, Gs), thread_create(G, T, []) ), Ts),
	forall(member(T, Ts), ( thread_join(T, S), ( S == true -> true ; writeq(S), nl ) )).
run(Gs) :- forall(member(G, Gs), G).

show(G) :- catch(G, error(E, _), ( writeq(E), nl )).

same(I) :- file('use_module_threads/slow', F), use_module(F), first(X), last(Y), assertz(got(I, X, Y)).

consulted(I) :- file('use_module_threads/plain', F), ensure_loaded(F), plain(X), assertz(got(I, X, X)).

library(I) :- use_module(library(ugraphs)), vertices_edges_to_ugraph([a], [], G), assertz(got(I, G, G)).

report(What) :- findall(X-Y, retract(got(_, X, Y)), L), writeq(What-L), nl.

main :-
	run([same(1), same(2), same(3)]), report(same),
	run([consulted(1), consulted(2), consulted(3)]), report(plain),
	run([library(1), library(2), library(3)]), report(library),
	findall(M, ( current_module(M), M == ugraphs ), Ms), writeq(Ms), nl,

	% Two that use each other

	file('use_module_threads/ring_a', RA), file('use_module_threads/ring_b', RB),
	run([show(( use_module(RA), ring_a(X), assertz(got(1, a, X)) )), show(( use_module(RB), ring_b(Y), assertz(got(2, b, Y)) ))]),
	findall(P, got(_, _, P), Ps), sort(Ps, S), writeq(ring-S), nl,

	% One whose directive makes threads that use it, and waits for them

	file('use_module_threads/maker', Mk), use_module(Mk), made(Z), writeq(made(Z)), nl.
