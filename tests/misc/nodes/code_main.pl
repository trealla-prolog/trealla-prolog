% Node A of tests/misc/nodes_code.sh, at ws://127.0.0.1:3475/node: code sent to other nodes by hash, Closing the gaps 3
% of docs/web-actors.md. B trusts A, C restricts it and D speaks only tpl-node.1 (nodes/code_peer.pl).

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module('code/shipped').
:- use_module('code/clash').
:- use_module('code/mine').
:- use_module('code/needs_plain').
:- use_module('code/cyc_a').

a('ws://127.0.0.1:3475/node').
b('ws://127.0.0.1:3476/node').
c('ws://127.0.0.1:3477/node').
d('ws://127.0.0.1:3478/node').

main :-
	a(A), b(B), c(C), d(D),
	node_start([port(3475), name(A), tick(2), peers([peer(B, k1, trusted), peer(C, k2, trusted), peer(D, k3, trusted)])]),
	await_node(B, 100),
	await_node(C, 100),
	await_node(D, 100),
	shipped(B),
	refused(B),
	sender_errors(B),
	restricted(C),
	old_dialect(D),
	loader,
	halt.

% The first spawn sends shipped and helper, helper first; the second sends nothing, as B holds both: A's copy of the
% text is spoiled after the first, which B would refuse by its hash. A goal exported by a module sent goes qualified.

shipped(B) :-
	actor_self(Me),
	actor_spawn(shipped:worker(Me), _, [node(B), code(shipped)]),
	recv(worked(X), R1),
	say(shipped, R1-X),
	retract(webnodes:code_text(shipped, H, _, F)),
	assertz(webnodes:code_text(shipped, H, 'spoiled', F)),
	actor_spawn(shipped:ping(Me), _, [node(B), code(shipped)]),
	recv(pong, R2),
	say(sent_once, R2),
	actor_spawn(ping(Me), _, [node(B), code([shipped])]),
	recv(pong, R3),
	say(unqualified, R3),
	actor_spawn(report(Me), _, [node(B)]),
	recv(report(L, I), R4),
	say(loaded_on_b, R4-L-I).

% B holds another version of clash, and a module mine of its own.

refused(B) :-
	spawn_error(clash:v(_), B, [code(clash)], E1),
	say(other_version, E1),
	spawn_error(mine:m, B, [code(mine)], E2),
	say(own_module, E2).

% Refused before anything is sent.

sender_errors(B) :-
	spawn_error(needs_plain:n, B, [code(needs_plain)], E1),
	say(dependency_not_node_code, E1),
	spawn_error(true, B, [code(nowhere)], E2),
	say(not_node_code, E2),
	spawn_error(true, B, [code(42)], E3),
	say(not_an_atom, E3),
	spawn_error(true, B, [code(_)], E4),
	say(variable, E4),
	catch((node_code(nowhere), E5 = none), error(E5, _), true),
	say(node_code_elsewhere, E5),
	spawn_error(cyc_a:a, B, [code(cyc_a)], E6),
	say(modules_load_each_other, E6).

% C restricts A: a spawn with code is refused, before any text goes.

restricted(C) :-
	spawn_error(shipped:ping(_), C, [code(shipped)], E),
	(E = permission_error(spawn, option, code(_)) -> say(restricted, permission_error(spawn, option, code)) ; say(restricted, E)).

% D speaks only tpl-node.1: spawns work, but not with code.

old_dialect(D) :-
	actor_self(Me),
	actor_spawn(actor_send(Me, hi), _, [node(D)]),
	recv(hi, R),
	say(old_dialect_spawn, R),
	spawn_error(shipped:ping(Me), D, [code(shipped)], E),
	say(old_dialect_code, E).

% The far side's loader, called here: a text loads only if it reads whole, with the operators it declares, exports and
% imports, and only with its hash and its own module's declaration; then it is held, and another version refused.

loader :-
	load(bad1, ':- module(bad1, [p/0]).\np :- .\nq.\n', E1),
	say(syntax_error, E1),
	(current_predicate(bad1:_) -> say(syntax_error_loaded, yes) ; say(syntax_error_loaded, no)),
	code_hash_of(':- module(bad2, []).\n', H2),
	catch(webnodes:load_texts([code(bad2, H2, ':- module(bad2, []).\nx.\n')], test, trusted), error(E2, _), true),
	(E2 = domain_error(node_code_hash, _) -> say(wrong_hash, domain_error(node_code_hash)) ; say(wrong_hash, E2)),
	load(bad3, ':- module(other, []).\n', E3),
	say(other_module, E3),
	load(bad4, 'x.\n:- module(bad4, []).\n', E4),
	say(not_first, E4),
	load(ops1, ':- module(ops1, [q/1]).\n:- op(700, xfx, ~~>).\nq(a ~~> b).\n', E5),
	say(declared_op, E5),
	load(ops2, ':- module(ops2, [op(700, xfx, <~~), r/1]).\nr(a <~~ b).\n', E6),
	say(exported_op, E6),
	load(ops3, ':- module(ops3, [s/1]).\n:- use_module(library(clpz)).\ns(X) :- X #= 1 + 2.\n', E7),
	say(imported_op, E7),
	ops1:q(Q), ops3:s(S),
	format("loaded: ~k ~w~n", [Q, S]),
	load(ops1, ':- module(ops1, [q/1]).\n:- op(700, xfx, ~~>).\nq(a ~~> b).\n', E8),
	say(held, E8),
	load(ops1, ':- module(ops1, [q/1]).\nq(c).\n', E9),
	say(other_version_here, E9).

load(M, Text, E) :-
	code_hash_of(Text, H),
	catch((webnodes:load_texts([code(M, H, Text)], test, trusted), E = ok), error(E0, _), true),
	(var(E) -> (E0 = syntax_error(_) -> E = syntax_error ; E = E0) ; true).

code_hash_of(Text, H) :- webnodes:code_hash(Text, H).

spawn_error(Goal, N, Opts, E) :-
	catch((actor_spawn(Goal, _, [node(N)|Opts]), E = none), error(E, _), true).

await_node(N, Tries) :-
	(	catch(node_connect(N), _, fail) -> true
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_node(N, T1)
	;	say(no_node, N), halt(1)
	).

recv(Pattern, R) :-
	(actor_recv(Pattern, [timeout(5)]) -> R = got ; R = timeout).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
