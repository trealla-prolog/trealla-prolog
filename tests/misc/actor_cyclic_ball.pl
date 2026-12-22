:- use_module(library(actors)).
:- initialization(main).

% An actor that dies of a cyclic ball. A caught ball keeps its cycles, and assertz/1 refuses a cyclic term, so the death
% path cuts them: a thread actor's reason and one passed along a link are facts. Else the watchers heard a
% representation_error(cyclic_term) in the ball's place, or nothing.

cyc(ball) :- X = f(X, k), throw(X).
cyc(error) :- X = f(X), atom_length(X, _).

die(K) :- sleep(0.02), cyc(K).
linked(K, O) :- actor_spawn(die(K), _, [link(true)|O]), actor_recv(_).

heard(ball, exception(f(X, k))) :- nonvar(X), acyclic_term(X).
heard(error, exception(error(type_error(atom, f(X)), _))) :- nonvar(X), acyclic_term(X).

reason(down(_, _, R), R).
reason(exit(_, R), R).

t(N, K, G) :- write(N-K), write(': '), ( G, actor_recv(M, [timeout(5)]), reason(M, R), heard(K, R) -> write(ok) ; write(wrong) ), nl.

% A build without threads prints the same lines

opts(task, []).
opts(thread, O) :- ( current_prolog_flag(threads, true) -> O = [thread(true)] ; O = [] ).

main :-
	actor_flag(trap_exit, true),
	forall((opts(W, O), member_(K, [ball,error])), (
		t(W-monitor, K, actor_spawn(die(K), _, [monitor(_)|O])),
		t(W-link, K, actor_spawn(die(K), _, [link(true)|O])),
		t(W-chain, K, actor_spawn(linked(K, O), _, [monitor(_)|O]))
	)),
	halt.

member_(X, [X|_]).
member_(X, [_|T]) :- member_(X, T).
