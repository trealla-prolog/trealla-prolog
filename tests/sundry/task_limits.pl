% A sandbox's limits, step 5 of docs/web-actors.md's sandboxed level: '$task_limits'/2 gives a sandboxed actor a budget
% of inferences for each message it takes and a memory limit, and past either it ends, with inference_limit_exceeded
% or resource_error(stack), whatever it catches or cleans up, a loop of builtins and a lambda's included. Bigint work
% and password hashing are paid for from the budget, and what it holds, strings and bigints too, counts against the
% memory. Each runs on a thread of its own, as a sandbox's actors do on a node, so one that loops holds up nothing
% here; with no threads the lines are printed as they would be, as for a case this build can't run (skip/1).

:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module(library(yall)).
:- initialization(main).

loop :- loop.

% A string twice as long N times over, which takes few goals and fewer cells: what it holds is the account's to count.

dbl(0, S, S) :- !.
dbl(N, S0, S) :- string_concat(S0, S0, S1), N1 is N - 1, dbl(N1, S1, S).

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

% Strings and bigints count only where the allocator keeps accounts (not 32-bit); password hashing needs TLS.

skip(Name) :- memberchk(Name, [string_doubling, big_bigint, many_strings]), \+ '$task_accounts'.
skip(Name) :- memberchk(Name, [password_hash, password_check, password_hash_within]),
	\+ predicate_property(crypto_password_hash(_, _), built_in).

run(H, Name, B, Mem, G, Then, Want) :-
	(	( var(H) ; skip(Name) )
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

% Code of a module of the node's own, not a sandbox's nor a library's: a block it opens holds off the limits and a kill
% till it closes, though they come while it spins.

trusted_module :-
	format(string(Text), "~s~s~s~s", [
		":- module(trusted, []).\n",
		":- dynamic(done/1).\n",
		"block_work(Tag, Secs) :- sig_atomic((get_time(T0), T is T0 + Secs, spin_until(T), assertz(done(Tag)))).\n",
		"spin_until(T) :- get_time(N), ( N >= T -> true ; spin_until(T) ).\n"
	]),
	load_text(Text, []).

block_done(H, Tag) :-
	( var(H) -> Done = yes ; trusted:done(Tag) -> Done = yes ; Done = no ),
	format("~w_done: ~w~n", [Tag, Done]).

kill_soon(P) :- ( task_recv(never, [timeout(0.3)]) -> true ; actor_exit(P, kill) ).

messages(P) :-
	forall(between(1, 5, _), actor_send(P, go_on)),
	actor_send(P, stop).

main :-
	(	current_prolog_flag(threads, true)
	->	actor_self(Me),
		actor_spawn(host(Me), H, [thread(true)]),
		'$sandbox_module'(sb1, 1),
		trusted_module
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
	run(H, setup_library_loop, B, 0, user:(L0 = [a|L0], setup_call_cleanup(lists:last(L0, _), true, true)), none, inference_limit_exceeded),
	run(H, setup_library_memory, 100000000, 10000000, user:setup_call_cleanup(lists:nth0(2000000, _, x), true, true), none, resource_error(stack)),
	run(H, setup_library_killed, 1000000000, 0, user:(L3 = [a|L3], setup_call_cleanup(lists:last(L3, _), true, true)), kill_soon, killed),
	run(H, trusted_block, B, 0, user:(trusted:block_work(budget, 0.3), loop), none, inference_limit_exceeded),
	block_done(H, budget),
	run(H, trusted_block_killed, 1000000000, 0, user:(trusted:block_work(kill, 0.8), loop), kill_soon, killed),
	block_done(H, kill),
	run(H, lambda_loop, B, 0, user:maplist([_]>>(repeat, fail), [1]), none, inference_limit_exceeded),
	run(H, findall_loop, B, 0, user:findall(X, (repeat, X = 1), _), none, inference_limit_exceeded),
	run(H, own_limit_inside, B, 0, user:call_with_inference_limit(loop, 100000000, _), none, inference_limit_exceeded),
	run(H, not_renewed, B, 0, user:(work(300000), work(300000), work(300000), work(300000)), none, inference_limit_exceeded),
	run(H, renewed_by_messages, B, 0, user:server(300000), messages, true),
	run(H, long_list, 100000000, 10000000, user:(length(L, 2000000), L = [_|_]), none, resource_error(stack)),
	run(H, long_list_caught, 100000000, 10000000, user:catch((length(L1, 2000000), L1 = [_|_]), _, loop), none, resource_error(stack)),
	run(H, findall_list, 100000000, 10000000, user:(findall(Y, between(1, 3000000, Y), L2), L2 = [_|_]), none, resource_error(stack)),
	run(H, findall_collecting, 20000000, 10000000, user:findall(Z, (repeat, Z = a), _), none, resource_error(stack)),
	run(H, string_doubling, B, 10000000, user:dbl(25, "ab", _), none, resource_error(stack)),
	run(H, big_bigint, B, 10000000, user:(X is 1 << 200000000, X > 0), none, resource_error(stack)),
	run(H, many_strings, B, 10000000, user:findall(S, (between(1, 40, _), dbl(19, "ab", S)), _), none, resource_error(stack)),
	run(H, bigint_power, B, 0, user:(X1 is 3^30000000, X1 > 0), none, inference_limit_exceeded),
	run(H, bigint_power_caught, B, 0, user:catch((X2 is 3^30000000, X2 > 0), _, true), none, inference_limit_exceeded),
	run(H, bigint_power_killed, 1000000000000, 0, user:(X3 is 3^300000000, X3 > 0), kill_soon, killed),
	run(H, bigint_gcd, 10000000, 0, user:(A is 1 << 3000000 + 1, C is 1 << 2999999 + 3, G is gcd(A, C), G > 0), none, inference_limit_exceeded),
	run(H, bigint_print, 100000, 0, user:(Y is 1 << 2000000, format(atom(_), "~d", [Y])), none, inference_limit_exceeded),
	run(H, bigint_within, B, 0, user:(Z is 3^100000, _ is Z mod 1000, format(atom(_), "~d", [Z])), none, true),
	run(H, password_hash, B, 0, user:crypto_password_hash(secret, _, [cost(24)]), none, inference_limit_exceeded),
	run(H, password_check, B, 0, user:crypto_password_hash(secret, '$pbkdf2-sha512$t=16777216$c2FsdHNhbHQ$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'), none, inference_limit_exceeded),
	run(H, password_hash_within, B, 0, user:(crypto_password_hash(secret, _, [cost(10)]), crypto_password_hash(secret, '$pbkdf2-sha512$t=1024$c2FsdHNhbHQ$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') -> true ; true), none, true),
	run(H, within_limits, B, 10000000, user:work(1000), none, true).
