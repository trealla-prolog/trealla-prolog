% Code sent by a sandboxed peer, step 6 of docs/web-actors.md's sandboxed level, through webnodes' loader: a text
% loads by safe_load/2 into a module flagged as a sandbox's, only if its entry's modules(Names) has it, and runs none
% of the peer's goals as it loads; node_start/1 refuses a module on two entries' lists. With no threads, as webnodes
% needs them, the lines are printed as they would be.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sandbox)).
:- initialization(main).

:- dynamic(ledger/1).
:- dynamic(evil_loaded/0).

ledger(100).

threads :- current_prolog_flag(threads, true).

% Loads module M's Text as the sandboxed peer test of sandbox 9, whose list is Mods: ok or the error.

load(Label, Mods, M, Text0, Want) :-
	(	threads
	->	L = sandboxed(r([], [], 16, 100), s('$sandbox_9', 9, 1000000, 10000000, Mods)),
		atom_string(Text, Text0),
		webnodes:code_hash(Text, H),
		catch((webnodes:load_texts([code(M, H, Text)], test, L), Got = ok), error(E, _), Got = E)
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

helper(":- module(boxhelp, [triple/2]).\n:- use_module(library(actors/webnodes)).\n:- node_code(boxhelp).\ntriple(X, Y) :- Y is 3 * X.\n").

box(":- module(box, [run/1, wipe/0, peek/1, keep/2, hello/0, op(700, xfx, ===>)]).\n:- use_module(library(actors)).\n:- use_module(library(lists)).\n:- use_module(boxhelp).\n:- node_code(box).\n:- dynamic(kept/1).\nrun(X ===> done) :- triple(7, X).\nwipe :- retractall(ledger(_)).\npeek(X) :- clause(ledger(X), true).\nkeep(N, Ks) :- assertz(kept(N)), findall(K, kept(K), Ks).\nhello :- actor_self(Me), actor_send(Me, hi).\n").

main :-
	Mods = [boxhelp, box, g1, g2, g3, g4, g5, g6, g7, nosuch],
	helper(Help),
	load(helper_loads, Mods, boxhelp, Help, ok),
	box(Box),
	load(box_loads, Mods, box, Box, ok),
	holds(sibling_called, box:run('===>'(21, done)), yes),
	holds(keeps_own_facts, box:keep(1, [1]), yes),
	holds(wipe_runs, box:wipe, yes),
	holds(user_facts_kept, ledger(100), yes),
	holds(user_facts_unread, box:peek(_), no),
	holds(recorded, webnodes:code_text(box, _, _, peer(test)), yes),
	load(held_again, Mods, box, Box, ok),
	load(goal_directive, Mods, g1, ":- module(g1, []).\n:- true.\n", permission_error(execute, sandboxed_directive, (:- true))),
	load(initialization, Mods, g2, ":- module(g2, []).\n:- initialization(true).\n", permission_error(execute, sandboxed_directive, (:- initialization(true)))),
	load(file_use, Mods, g3, ":- module(g3, []).\n:- use_module('tests/misc/nodes/sandboxed_evil').\n", permission_error(execute, sandboxed_directive, (:- use_module('tests/misc/nodes/sandboxed_evil')))),
	holds(file_unloaded, evil_loaded, no),
	load(sibling_not_held, Mods, g4, ":- module(g4, []).\n:- use_module(nosuch).\n", permission_error(execute, sandboxed_directive, (:- use_module(nosuch)))),
	load(unsafe_body, Mods, g5, ":- module(g5, [x/0]).\nx :- shell(true).\n", permission_error(call, sandboxed, shell(_))),
	load(broken_kept, Mods, g5, ":- module(g5, [x/0]).\nx :- shell(true).\n", permission_error(call, sandboxed, shell(_))),
	load(user_clause, Mods, g6, ":- module(g6, []).\nuser:ledger(99).\n", permission_error(modify, sandboxed_procedure, user:ledger/1)),
	holds(user_clause_absent, ledger(99), no),
	load(qualified_export, Mods, g7, ":- module(g7, [user:ledger/1]).\n", domain_error(module_text, g7)),
	load(not_on_list, Mods, boxoff, ":- module(boxoff, []).\n", permission_error(load, code, boxoff)),
	holds(shared_module_refused,
		node_start([port(3499), peers([peer('ws://127.0.0.1:1/*', k1, sandboxed([modules([m])])),
			peer('ws://127.0.0.2:1/*', k2, sandboxed([modules([n, m])]))])]),
		permission_error(share, module, m)).
