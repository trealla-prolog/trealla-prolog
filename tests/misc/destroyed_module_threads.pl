% As sundry/destroyed_module_running.pl, by another thread: one imports into and asserts in module shared as another
% destroys it, over and over. Those landed in whatever module was made next, here one of the sibling_N a third makes,
% which in_temporary_module/3 then refused as in use: every round failed.

:- initialization(main).

:- dynamic(done/0).
:- dynamic(refused/1).

over :- done, !.
over :- refused(_).

destroyer :- over, !.
destroyer :-
	catch(shared:use_module(library(ordsets)), _, true),
	catch(destroy_module(shared), _, true),
	destroyer.

user_of_it :- over, !.
user_of_it :-
	catch(shared:use_module(library(ordsets)), _, true),
	catch(shared:(assertz(f(1)), assertz(f(2)), ( retract(f(1)) -> true ; true )), _, true),	% gone since: false
	catch(shared:dynamic(g/1), _, true),
	user_of_it.

nester :- over, !.
nester :- catch(nest(32), E, assertz(refused(E))), nester.

nest(0) :- !.
nest(D) :-
	D1 is D-1, atomic_concat(sibling_, D1, M),
	in_temporary_module(M, true, user:nest(D1)).

wait(0) :- !.
wait(_) :- refused(_), !.
wait(N) :- sleep(0.1), N1 is N-1, wait(N1).

main :-
	(	current_prolog_flag(threads, true) ->
		findall(T, ( member(G, [destroyer, user_of_it, nester]), thread_create(G, T, []) ), Ts),
		wait(100), assertz(done),
		findall(S, ( member(T, Ts), thread_join(T, S) ), Ss)
	;	nest(32), Ss = [true,true,true]
	),
	findall(E, refused(E), L), writeq([Ss, L]), nl.
