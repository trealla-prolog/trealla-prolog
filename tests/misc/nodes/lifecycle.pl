% For tests/misc/nodes.sh, each goal in a process of its own, on ports 3463 and 3464 before nodes.sh starts C and D
% there: node_start/1's errors and a node's lifecycle; the first node_start/1 refused once an actor is spawned; the
% path taken from the name; and two starts at once.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sockets)).

errors :-
	e(node_start([port(3463)]), no_cookie),
	e(node_start([cookie(c)]), no_port),
	e(node_start([cookie(c), name('ws://h/node')]), name_without_port),
	e(node_start([cookie(c), port(3463), max_message_size(infinite)]), infinite_max),
	e(node_start([cookie(c), port(3463), name(nope)]), bad_name),
	e(node_start([cookie(c), port(3463), tick(0)]), zero_tick),
	e(node_start([cookie(c), port(3463), ssl(none)]), ssl_not_list),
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

% A name with a path and no path(P): the node serves the name's path, at the name's port.

named_path :-
	node_start([cookie(c), name('ws://127.0.0.1:3463/mesh')]),
	status('/mesh', S1),
	say(name_path_served, S1),
	status('/node', S2),
	say(default_path_served, S2),
	node_stop.

% The whole response is read before closing, as a server still writing to a socket closed under it reports an error.

status(Path, Status) :-
	socket_client_open('127.0.0.1':3463, S, []),
	format(S, "GET ~a HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", [Path]),
	flush_output(S),
	read_line_to_string(S, Line),
	read_string(S, _, _),
	close(S),
	split_string(Line, " ", "", [_, St|_]),
	atom_string(Status, St).

% Two starts at once under one name, on two ports: one starts and the other is refused.

racing_starts :-
	thread_self(Main),
	forall(member(P, [3463, 3464]), thread_create(race(Main, P), _, [detached(true)])),
	thread_get_message(r(R1)),
	thread_get_message(r(R2)),
	msort([R1, R2], Rs),
	say(racing_starts, Rs),
	node_stop.

race(Main, P) :-
	catch((node_start([cookie(c), port(P), name('ws://h:3463/node')]), R = ok), error(E, _), R = E),
	thread_send_message(Main, r(R)).

e(G, Label) :-
	catch((G, R = succeeded), error(E, _), R = E),
	say(Label, R).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
