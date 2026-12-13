% For tests/misc/nodes.sh, each goal in a process of its own: node_start/1's errors and a node's lifecycle in one
% process, port 3463 (before nodes.sh starts C there); and the first node_start/1 refused once an actor is spawned.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).

errors :-
	e(node_start([port(3463)]), no_cookie),
	e(node_start([cookie(c)]), no_port),
	e(node_start([cookie(c), name('ws://h/node')]), name_without_port),
	e(node_start([cookie(c), port(3463), max_message_size(infinite)]), infinite_max),
	e(node_start([cookie(c), port(3463), name(nope)]), bad_name),
	e(node_start([cookie(c), port(3463), tick(0)]), zero_tick),
	e(node_connect('ws://127.0.0.1:3462/node'), connect_before_start),
	e(node_monitor('ws://127.0.0.1:3462/node'), monitor_before_start),
	e(actor_send(1@'ws://127.0.0.1:3462/node', x), send_before_start),
	(node_self(_) -> say(self_before_start, yes) ; say(self_before_start, no)),
	node_start([cookie(c), port(3463)]),
	node_self(Name),
	(sub_atom(Name, 0, _, _, 'ws://'), sub_atom(Name, _, _, 0, ':3463/node') -> say(default_name, ok) ; say(default_name, Name)),
	catch(node_start([cookie(c), port(3463)]), error(F, _), true),
	(F = permission_error(create, node, N), N == Name -> say(start_twice, permission_error(create, node, self)) ; say(start_twice, F)),
	node_stop,
	(nodes([]) -> say(nodes_after_stop, []) ; say(nodes_after_stop, not_empty)),
	e(node_start([cookie(c), port(3463), name('ws://h:3463/other')]), other_name_after_stop),
	node_start([cookie(c), port(3463)]),
	say(same_name_after_stop, ok),
	node_stop,
	node_stop,
	say(stop_twice, ok).

spawned_first :-
	actor_spawn(true, _),
	e(node_start([cookie(c), port(3463), name('ws://h:3463/node')]), start_after_spawn).

e(G, Label) :-
	catch((G, R = succeeded), error(E, _), R = E),
	say(Label, R).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
