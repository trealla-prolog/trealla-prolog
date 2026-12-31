% #1215: a thread destroying a module drops it from the imports of every other, and could write back those of one that
% another thread was emptying. The next module to take its place, in either thread, came with an import, so
% in_temporary_module/3 refused it. Before the fix this failed within 6 seconds.

:- initialization(main).

:- dynamic(done/0).
:- dynamic(refused/1).

over :- done, !.
over :- refused(_).

% Makes and empties one module after another, each with an import

importer :- over, !.
importer :-
	catch(in_temporary_module(private, use_module(library(ordsets)), true), E, assertz(refused(E))),
	importer.

% Destroys many in a row

nester :- over, !.
nester :- catch(nest(100), E, assertz(refused(E))), nester.

nest(0) :- !.
nest(D) :-
	D1 is D-1, atomic_concat(sibling_, D1, M),
	in_temporary_module(M, true, user:nest(D1)).

wait(0) :- !.
wait(_) :- refused(_), !.
wait(N) :- sleep(0.1), N1 is N-1, wait(N1).

main :-
	(	current_prolog_flag(threads, true) ->
		thread_create(importer, T1, []), thread_create(nester, T2, []),
		wait(100), assertz(done),
		thread_join(T1, S1), thread_join(T2, S2)
	;	nest(100), S1 = true, S2 = true
	),
	findall(E, refused(E), L), writeq([S1, S2, L]), nl.
