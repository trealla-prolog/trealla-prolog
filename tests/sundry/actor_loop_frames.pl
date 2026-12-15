% A server's or supervisor's loop keeps no frame a message. A clause that
% tested before its cut, or called a helper after a choice its condition left,
% kept one a message, so a long-running server grew without bound.

:- initialization(main).
:- use_module(library(gen_server)).
:- use_module(library(gen_statem)).
:- use_module(library(actors)).
:- use_module(library(actors/tasks)).

flat(Name, F) :-
	(	F < 200
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED ~w frames~n", [Name, F])
	).

% gen_server, with a timeout in every result.

gs(init(_, 0)).
gs(call(frames, _, S, reply(F, S))) :- statistics(max_frames, F).
gs(call(ping, _, S, reply(ok, S, infinite))).
gs(info(_, N0, noreply(N, infinite))) :- N is N0 + 1.
gs(cast(_, N0, noreply(N, 60))) :- N is N0 + 1.

server(Kind) :-
	gen_server_start(gs, x, B),
	forall(between(1, 2000, _), server_send(Kind, B)),
	gen_server_call(B, frames, F),
	gen_server_stop(B),
	flat(gen_server(Kind), F).

server_send(info, B) :- actor_send(B, hello).
server_send(cast, B) :- gen_server_cast(B, hello).
server_send(call, B) :- gen_server_call(B, ping, _).

% gen_statem, changing state each event.

sm(init(_, ok(a, 0))).
sm(state_enter).
sm(event(enter, _, _, D, keep_state(D))).
sm(event(call(F), frames, _, D, keep_state(D, [reply(F, Fr)]))) :- statistics(max_frames, Fr).
sm(event(info, _, a, D, next_state(b, D1, [timeout(60, t)]))) :- D1 is D + 1.
sm(event(info, _, b, D, next_state(a, D1))) :- D1 is D + 1.

statem :-
	gen_statem_start(sm, x, B),
	forall(between(1, 2000, _), actor_send(B, hello)),
	gen_statem_call(B, frames, F),
	gen_statem_stop(B),
	flat(gen_statem, F).

% supervisor/2 runs here while a driver calls it, ends a temporary child and
% restarts a permanent one, 300 times each.

supervisor(Strategy) :-
	actor_self(Me),
	actor_spawn(drive(Me, 300), _),
	supervisor([child(actor_recv(_), []), child(actor_recv(_), [])],
		[max_restarts(1000000), period(1), strategy(Strategy)]),
	statistics(max_frames, F),
	flat(supervisor(Strategy), F).

drive(Sup, N) :-
	forall(between(1, N, _),
		(	supervisor_start_child(Sup, child(actor_recv(_), [restart(temporary)]), T),
			actor_send(T, quit),
			supervisor_children(Sup, [P-_|_]),
			actor_send(P, quit),
			restarted(Sup, P)
		)),
	supervisor_stop(Sup).

restarted(Sup, P) :-
	supervisor_children(Sup, [Q-_|_]),
	( Q == P -> restarted(Sup, P) ; true ).

% library(actors/tasks)' supervisor loop runs here; each child tells a driver
% it is up, and the driver ends it 300 times.

task_supervisor :-
	task_actor_self(Me),
	task_actor_spawn(task_drive(Me, 300), D),
	tasks:'$task_sup_init'([task_kid(D)], 1000000, 1),
	statistics(max_frames, F),
	flat(task_supervisor, F).

task_kid(D) :- task_actor_self(P), task_actor_send(D, up(P)), task_actor_recv(_).

task_drive(Sup, N) :-
	forall(between(1, N, _), (task_actor_recv(up(P)), task_actor_send(P, quit))),
	task_actor_recv(up(_)),
	task_supervisor_stop(Sup).

main :-
	server(info),
	server(cast),
	server(call),
	statem,
	supervisor(one_for_one),
	supervisor(rest_for_one),
	supervisor(one_for_all),
	task_supervisor.
