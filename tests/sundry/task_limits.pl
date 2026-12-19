% A sandbox's limits, step 5 of docs/web-actors.md's sandboxed level: '$task_limits'/2 gives a sandboxed actor a budget
% of inferences for each message it takes and a memory limit, and past either it ends, with inference_limit_exceeded
% or resource_error(stack), whatever it catches or cleans up, a loop of builtins and a lambda's included. Each runs on
% a thread of its own, as a sandbox's actors do on a node, so one that loops holds up nothing here; with no threads
% the lines are printed as they would be.

:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module(library(yall)).
:- initialization(main).

loop :- loop.

work(0) :- !.
work(N) :- N1 is N - 1, work(N1).

% Works K steps, two goals each, for each message till stop.

server(K) :-
	actor_recv(M),
	(	M == stop -> true
	;	work(K), server(K)
	).

% Spawns each sandboxed actor on its thread, where it waits for go, so main watches it first.

host(Main) :-
	actor_recv(spawn(Name, B, Mem, G)),
	actor_spawn((actor_recv(go), '$task_sandbox'(1), '$task_limits'(B, Mem), G), P),
	actor_send(Main, made(Name, P)),
	host(Main).

run(H, Name, B, Mem, G, Then, Want) :-
	(	var(H)
	->	Why = Want
	;	actor_send(H, spawn(Name, B, Mem, G)),
		actor_recv(made(Name, P)),
		actor_monitor(P, R),
		actor_send(P, go),
		call(Then, P),
		( actor_recv(down(R, _, Why), [timeout(20)]) -> true ; Why = still_running )
	),
	(	Why == Want
	->	format("~w: ~q~n", [Name, Why])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name, Why, Want])
	).

none(_).

messages(P) :-
	forall(between(1, 5, _), actor_send(P, go_on)),
	actor_send(P, stop).

main :-
	(	current_prolog_flag(threads, true)
	->	actor_self(Me),
		actor_spawn(host(Me), H, [thread(true)]),
		'$sandbox_module'(sb1, 1)
	;	true
	),
	B = 1000000,
	run(H, loop, B, 0, user:loop, none, inference_limit_exceeded),
	run(H, builtins_loop, B, 0, user:(repeat, fail), none, inference_limit_exceeded),
	run(H, catch_all, B, 0, user:catch(loop, _, loop), none, inference_limit_exceeded),
	run(H, cleanup_loop, B, 0, user:setup_call_cleanup(true, loop, loop), none, inference_limit_exceeded),
	run(H, cleanup_in_recovery, B, 0, user:catch(loop, _, setup_call_cleanup(true, true, loop)), none, inference_limit_exceeded),
	run(H, setup_loop, B, 0, user:setup_call_cleanup((repeat, fail), true, true), none, inference_limit_exceeded),
	run(H, setup_loop_in_module, B, 0, sb1:setup_call_cleanup((repeat, fail), true, true), none, inference_limit_exceeded),
	run(H, lambda_loop, B, 0, user:maplist([_]>>(repeat, fail), [1]), none, inference_limit_exceeded),
	run(H, findall_loop, B, 0, user:findall(X, (repeat, X = 1), _), none, inference_limit_exceeded),
	run(H, own_limit_inside, B, 0, user:call_with_inference_limit(loop, 100000000, _), none, inference_limit_exceeded),
	run(H, not_renewed, B, 0, user:(work(300000), work(300000), work(300000), work(300000)), none, inference_limit_exceeded),
	run(H, renewed_by_messages, B, 0, user:server(300000), messages, true),
	run(H, long_list, 100000000, 10000000, user:(length(L, 2000000), L = [_|_]), none, resource_error(stack)),
	run(H, long_list_caught, 100000000, 10000000, user:catch((length(L1, 2000000), L1 = [_|_]), _, loop), none, resource_error(stack)),
	run(H, findall_list, 100000000, 10000000, user:(findall(Y, between(1, 3000000, Y), L2), L2 = [_|_]), none, resource_error(stack)),
	run(H, findall_collecting, 20000000, 10000000, user:findall(Z, (repeat, Z = a), _), none, resource_error(stack)),
	run(H, within_limits, B, 10000000, user:work(1000), none, true).
