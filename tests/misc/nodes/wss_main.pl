% Node A of tests/misc/nodes_wss.sh, the node layer over wss://: A at wss://127.0.0.1:3451/node drives B
% (nodes/peer.pl, port 3452, A's cookie) and C (port 3453, another cookie), and starts node E twice to dial A, once
% trusting the test certificate and once not. Every node serves tests/misc/tls_socket_cert.pem, which the script's
% SSL_CERT_FILE names. Pids are printed as pid@Node, as task ids vary.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sockets)).
:- use_module(library(lists)).

a('wss://127.0.0.1:3451/node').
b('wss://127.0.0.1:3452/node').
c('wss://127.0.0.1:3453/node').

ssl_opts([certificate_file('tests/misc/tls_socket_cert.pem'), key_file('tests/misc/tls_socket_key.pem')]).

% Whether this build can run the test: threads, and a TLS server with the test certificate.

can_run :-
	current_prolog_flag(threads, true),
	ssl_opts([certificate_file(C), key_file(K)]),
	catch(socket_server_open('127.0.0.1':0, SS, [ssl(true), certfile(C), keyfile(K)]), _, fail),
	socket_server_close(SS).

main(BPid, Tpl) :-
	a(A), b(B), c(C),
	ssl_opts(SSL),
	node_start([port(3451), name(A), cookie(secret), tick(2), ssl(SSL)]),
	actor_spawn(served, _, [name(asrv), thread(true)]),		% so it answers E while A waits in shell/2
	await_node(B, 100),
	await_port(3453, 100),
	nodes(Ns),
	say(connected, Ns),
	sends(B),
	calls(A, B),
	spawns(B),
	dialed_in(Tpl),
	cookie(C),
	killed(B, BPid).

% Sends both ways, and one larger than a TLS record.

sends(B) :-
	actor_self(Me),
	actor_send(ctl@B, ping(Me, 1)),
	(actor_recv(pong(P, 1), [timeout(5)]) -> abstract(P, P1), say(pong, P1) ; say(pong, timeout)),
	big(60000, Big),
	actor_send(ctl@B, len(Me, Big)),
	(actor_recv(len(N), [timeout(5)]) -> say(big_send, N) ; say(big_send, timeout)).

calls(A, B) :-
	actor_self(Me),
	(catch(actor_call(srv@B, hi, R1, 5), error(E, _), R1 = E) -> true ; R1 = failed),
	say(call_b, R1),
	actor_send(ctl@B, call(Me, asrv@A, ping)),
	(actor_recv(b_called(R2), [timeout(5)]) -> say(call_from_b, R2) ; say(call_from_b, timeout)).

spawns(B) :-
	actor_self(Me),
	actor_spawn(actor_send(Me, hello), P, [node(B)]),
	abstract(P, P1),
	say(spawn_pid, P1),
	(actor_recv(hello, [timeout(5)]) -> say(spawned_sends, got) ; say(spawned_sends, timeout)).

% E dials A, so A serves TLS too: trusting the certificate it calls A's asrv; not trusting it, it is refused.

dialed_in(Tpl) :-
	flush_output,
	format(atom(T), "~w -q -f tests/misc/nodes/wss_main.pl -g \"dialer(3454, trusted_dial_in)\" </dev/null", [Tpl]),
	shell(T, _),
	format(atom(U), "env -u SSL_CERT_FILE ~w -q -f tests/misc/nodes/wss_main.pl -g \"dialer(3455, untrusted_dial_in)\" </dev/null", [Tpl]),
	shell(U, _).

dialer(Port, Label) :-
	a(A),
	ssl_opts(SSL),
	format(atom(Name), "wss://127.0.0.1:~d/node", [Port]),
	node_start([port(Port), name(Name), cookie(secret), ssl(SSL)]),
	catch((node_connect(A), E = none), E, true),
	(	E == none ->
		(catch(actor_call(asrv@A, ping, R, 5), error(F, _), R = F) -> true ; R = failed)
	;	E = error(_, context(_, connect(ssl_error(Why, _)))) -> R = refused(Why)
	;	R = E
	),
	say(Label, R),
	halt.

cookie(C) :-
	catch(node_connect(C), error(F, context(_, closed(Code, Text))), true),
	atom_string(T, Text),
	say(wrong_cookie, F-closed(Code, T)).

killed(B, BPid) :-
	actor_self(Me),
	node_monitor(B),
	actor_send(ctl@B, spawn(Me, k, [])),
	(actor_recv(spawned(k, P), [timeout(5)]) -> true ; say(no_b_actor, k), halt(1)),
	actor_monitor(P, Ref),
	format(atom(Kill), "kill -9 ~d", [BPid]),
	shell(Kill),
	(actor_recv(nodedown(B), [timeout(10)]) -> say(killed_nodedown, got) ; say(killed_nodedown, timeout)),
	(actor_recv(down(Ref, _, W), [timeout(5)]) -> say(killed_monitor, W) ; say(killed_monitor, timeout)),
	nodes(Ns),
	(memberchk(B, Ns) -> say(b_after_kill, listed) ; say(b_after_kill, gone)).

served :-
	actor_recv(M),
	(M = '$call'(F, Req) -> actor_reply(F, got(Req)) ; true),
	served.

% Helpers...

await_node(N, Tries) :-
	(	catch(node_connect(N), _, fail) -> true
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_node(N, T1)
	;	say(no_node, N), halt(1)
	).

await_port(Port, Tries) :-
	(	catch(socket_client_open('127.0.0.1':Port, S, []), _, fail) -> close(S)
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_port(Port, T1)
	;	say(no_port, Port), halt(1)
	).

big(N, Big) :-
	length(L, N),
	maplist(=(a), L),
	atom_chars(Big, L).

abstract(T0, T) :-
	(	var(T0) -> T = T0
	;	T0 = X@N, integer(X) -> T = pid@N
	;	compound(T0) -> T0 =.. [F|As0], maplist(abstract, As0, As), T =.. [F|As]
	;	T = T0
	).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
