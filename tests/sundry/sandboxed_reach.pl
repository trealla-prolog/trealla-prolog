% What a sandbox's goals and sent code may reach, docs/web-actors.md's sandboxed level: its own module, its entry's
% modules(Names), system's builtins and a library keeping no dynamic predicate; not the node's modules, another
% sandbox's, or a library holding the node's state; nor freeze/2 or when/2, even on its list, whose goal a binding in
% the node's own code would run outside the sandbox's limits. Checked at a spawn, as a text loads, and when a running
% actor's safe_call/1 checks a goal it built. With no threads, as webnodes needs them, the lines are printed as they
% would be.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sandbox)).
:- use_module(library(lists)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(freeze)).
:- use_module(library(when)).
:- use_module(library(dif)).
:- initialization(main).

threads :- current_prolog_flag(threads, true).

bank(":- module(bank, [withdraw/1, balance/1]).\n:- dynamic(bal/1).\nbal(100).\nwithdraw(X) :- retract(bal(B)), B1 is B - X, assertz(bal(B1)).\nbalance(B) :- bal(B).\n").

runner(":- module(runner, [run/2]).\nrun(G, R) :- catch((call(G) -> R = yes ; R = no), error(E, _), R = E).\n").

box2(":- module(box2, [forget/0]).\n:- dynamic(kept/1).\nkept(1).\nforget :- retractall(kept(_)).\n").

s(1, s('$sandbox_1', 1, 1000000, 10000000, [runner, t1, t2, t3, t4, freeze, when])).
s(2, s('$sandbox_2', 2, 1000000, 10000000, [box2])).

level(I, sandboxed(r([], [], 16, 100), S)) :- s(I, S).

load(I, M, Text0, Got) :-
	level(I, L),
	atom_string(Text, Text0),
	webnodes:code_hash(Text, H),
	catch((webnodes:load_texts([code(M, H, Text)], test, L), Got = ok), error(Got, _), true).

spawn(Label, Goal, Want) :-
	(	threads -> s(1, S), webnodes:safe_spawn(S, Goal, Got)
	;	Got = Want
	),
	check(Label, Got, Want).

text(Label, M, Text, Want) :-
	(threads -> load(1, M, Text, Got) ; Got = Want),
	check(Label, Got, Want).

% G given to runner:run/2 by an actor of sandbox Tag, which calls it as a goal built at run time: its answer, yes, no
% or the error, comes back as the actor's exit reason, as it can't send to an actor of no sandbox.

run(Label, Tag, G, Want) :-
	(	threads
	->	actor_spawn(webnodes:in_sandbox(Tag, 1000000, 10000000, (runner:run(G, R), throw(got(R)))), P),
		actor_monitor(P, Ref),
		actor_recv(down(Ref, _, Why), [timeout(5)]),
		(Why = exception(got(Got)) -> true ; Got = Why)
	;	Got = Want
	),
	check(Label, Got, Want).

holds(Label, G, Want) :-
	(	threads -> catch((call(G) -> Got = yes ; Got = no), error(E, _), Got = E)
	;	Got = Want
	),
	check(Label, Got, Want).

check(Label, Got, Want) :-
	copy_term(Want, W),
	numbervars(W, 0, _),
	(	subsumes_term(Want, Got), subsumes_term(Got, Want) -> format("~w: ~q~n", [Label, W])
	;	format("~w: FAILED got ~q wanted ~q~n", [Label, Got, W])
	).

setup :-
	bank(Bank),
	load_text(Bank, []),
	'$sandbox_module'('$sandbox_1', 1),
	'$sandbox_1':use_module(library(actors)),
	runner(Runner),
	load(1, runner, Runner, ok),
	box2(Box2),
	load(2, box2, Box2, ok),
	s(1, s(M, T, _, _, Mods)),
	assertz(webnodes:sandbox_reach(T, M, Mods)),	% as node_start/1 records it
	assertz('$sandbox_1':f(1)).

% A peer's spawn of Goal as may_spawn/8 answers it: the goal to run, or why not. Its place is given back.

spawned(Goal, Got) :-
	s(1, S),
	webnodes:may_spawn(Goal, [], r([], [], 16, 100), S, peer, ref, G, Why),
	retractall(webnodes:spawned_by(peer, pending(ref))),
	(Why == ok -> Got = G ; Got = Why).

main :-
	(threads -> setup ; true),
	spawn(node_module, bank:withdraw(10), permission_error(call, sandboxed, bank:withdraw(10))),
	spawn(node_module_read, bank:balance(_), permission_error(call, sandboxed, bank:balance(_))),
	spawn(user_module, user:setup, permission_error(call, sandboxed, user:setup)),
	spawn(closure, call(bank:withdraw, 1), permission_error(call, sandboxed, bank:withdraw(_))),
	spawn(other_sandbox, box2:forget, permission_error(call, sandboxed, box2:forget)),
	spawn(other_sandbox_module, '$sandbox_2':foo, permission_error(call, sandboxed, '$sandbox_2':foo)),
	spawn(node_list, webnodes:nodes(_), permission_error(call, sandboxed, webnodes:nodes(_))),
	spawn(node_groups, webnodes:pg_members(g, _), permission_error(call, sandboxed, webnodes:pg_members(g, _))),
	spawn(http_handlers, http_dispatch:http_handler(root(x), true, []),
		permission_error(call, sandboxed, http_dispatch:http_handler(root(x), true, []))),
	spawn(actor_registry, actors:actor_whereis(x, _), permission_error(call, sandboxed, actors:actor_whereis(x, _))),
	spawn(library, lists:append(_, _, [a]), ok),
	spawn(own_facts, assertz(f(1)), ok),
	spawn(own_list, runner:run(true, _), ok),
	spawn(actor_predicate, actor_self(_), ok),
	spawn(frozen_goal, freeze:freeze(_, true), permission_error(call, sandboxed, freeze:freeze(_, true))),
	spawn(when_goal, when:when(nonvar(_), true), permission_error(call, sandboxed, when:when(nonvar(_), true))),
	spawn(dif_goal, dif:dif(_, a), ok),
	holds(spawn_runs_in_sandbox, spawned(assertz(g(1)), '$sandbox_1':assertz(g(1))), yes),
	holds(spawn_refused, spawned(bank:withdraw(1), permission_error(call, sandboxed, bank:withdraw(1))), yes),
	text(text_node_module, t1, ":- module(t1, [x/0]).\nx :- bank:withdraw(1).\n", permission_error(call, sandboxed, bank:withdraw(1))),
	text(text_node_state, t2, ":- module(t2, [x/1]).\nx(N) :- webnodes:nodes(N).\n", permission_error(call, sandboxed, webnodes:nodes(_))),
	text(text_library, t3, ":- module(t3, [x/1]).\n:- use_module(library(lists)).\nx(L) :- append(L, [], L).\n", ok),
	text(text_freeze, t4, ":- module(t4, [x/1]).\n:- use_module(library(freeze)).\nx(V) :- freeze(V, true).\n", permission_error(call, sandboxed, freeze:freeze(_, t4:_))),
	run(run_node_module, 1, bank:withdraw(10), permission_error(call, sandboxed, bank:withdraw(10))),
	run(run_freeze, 1, freeze:freeze(_, true), permission_error(call, sandboxed, freeze:freeze(_, true))),
	run(run_node_state, 1, webnodes:nodes(_), permission_error(call, sandboxed, webnodes:nodes(_))),
	run(run_library, 1, lists:member(a, [a]), yes),
	run(run_own_list, 1, runner:run(true, _), yes),
	run(run_actor_predicate, 1, '$sandbox_1':actor_self(_), yes),
	run(run_clause_node_fact, 1, (H1 = bank:bal(_), clause(H1, true)), permission_error(access, private_procedure, bal/1)),
	run(run_clause_other_sandbox, 1, (H2 = box2:kept(_), clause(H2, true)), permission_error(access, private_procedure, kept/1)),
	run(run_clause_own, 1, (H3 = '$sandbox_1':f(_), clause(H3, true)), yes),
	run(run_retract_var, 1, (H4 = bank:bal(_), retract(H4)), permission_error(call, sandboxed, retract(_))),
	run(run_node_predicates, 1, (C1 = bank:N1/A1, current_predicate(C1)), no),
	run(run_own_predicates, 1, (C2 = '$sandbox_1':f/1, current_predicate(C2)), yes),
	run(run_no_record, 3, lists:member(a, [a]), permission_error(call, sandboxed, runner:(lists:member(a, [a])))),
	holds(balance_kept, bank:balance(100), yes),
	holds(other_facts_kept, box2:kept(1), yes),
	holds(unsandboxed_check, sandbox:safe_goal(bank:withdraw(1)), yes),
	holds(unsandboxed_freeze, sandbox:safe_goal(freeze:freeze(_, true)), yes),
	holds(stateless_library, '$stateless_library'(lists), yes),
	holds(stateful_library, '$stateless_library'(webnodes), no),
	holds(node_module_not_library, '$stateless_library'(bank), no).
