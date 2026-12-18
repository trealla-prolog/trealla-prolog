:- module(sockets, [socket_client_open/3,
	socket_server_open/3,
	socket_server_accept/4,
	socket_server_close/1,
	current_host/1
	]).

:- use_module(library(error)).

%% socket_client_open(+Addr, -Stream, +Options).
%
% Open a socket to a server, returning a stream. Addr must satisfy:
%
%    `Addr = unix(Path)`.
%    `Addr = inet(Address,Port)`.
%    `Addr = Address:Port`.
%    `Addr = Port`.
%
% The following options are available:
%
%  * `udp(+Boolean)`: Socket is UDP (default is TCP)
%  * `ssl(+Boolean)`: Socket is SSL/TLS (default is normal) if TCP
%  * `verify(+Boolean)`: With SSL, check the server's certificate chain and that it names the host (default true)
%  * `cacert(+Filename)`: With SSL, trust the CAs in Filename instead of the system store
%  * `server_name(+Host)`: With SSL, send Host as the server name (SNI) and verify the certificate against it, rather than the address connected to
%  * `timeout(+Secs)`: The stream's read timeout, as set_stream/2's. It also bounds connecting, over every address the
%    host has, and the TLS handshake as a whole, which throw `socket_error(etimedout, Address)` if they take longer
%  * `alias(+Alias)`: Set an alias to the stream
%  * `eof_action(+Action)`: Defined what happens if the end of the stream is reached. Values: `error`, `eof_code` and `reset`.
%  * `type(+Type)`: Type can be `text` or `binary`. Defines the type of the stream, if it's optimized for plain text
%    or just binary
%
% A failed check throws `ssl_error(Reason, Address)`, Reason one of `certificate_verify_failed`,
% `hostname_mismatch`, `ip_address_mismatch`, `cacert_load_failed` or `handshake_failed`,
% or `unavailable` without SSL support or, with verify(true), on OpenSSL older than 1.0.2.
%
% The socket already exists by the time options are applied, so an
% option error must not leak the fd and the stream slot. Before this,
% a bad option left the socket open with no handle reachable from the
% caller - 1024 failed opens exhausted MAX_STREAMS and every later
% open raised resource_error(too_many_streams).
%
% close/1 is itself wrapped so a failure there cannot replace the
% option error the caller actually needs to see.

'$sock_opts'(S, Options) :-
	catch(set_stream(S, Options),
	      E,
	      ( catch(close(S), _, true), throw(E) )).

socket_client_open(Addr0, Stream, Options) :-
	( var(Addr0) ->
		throw(error(instantiation_error, socket_client_open/3))
	; true
	),
	Addr0 = unix(Path), !,
	must_be(var, Stream),
	must_be(list, Options),
	atom(Path),
	atom_concat('unix://', Path, Addr),
	'$client'(Addr, _, _, Stream, Options),
	'$sock_opts'(Stream, Options).

socket_client_open(Addr0, Stream, Options) :-
	( var(Addr0) ->
		throw(error(instantiation_error, socket_client_open/3))
	; true
	),
	Addr0 = inet(Address,Port), !,
	must_be(var, Stream),
	must_be(list, Options),
	(	atom(Address), '$sock_port'(Port, P) ->
		true
	; throw(error(type_error(socket_address, Address:Port), socket_client_open/3))
	),
	'$client'(Address:P, _, _, Stream, Options),
	'$sock_opts'(Stream, Options).

socket_client_open(Addr, Stream, Options) :-
	( var(Addr) ->
		throw(error(instantiation_error, socket_client_open/3))
	; true
	),
	Addr = Address:Port, !,
	must_be(var, Stream),
	must_be(list, Options),
	(	atom(Address), '$sock_port'(Port, P) ->
		true
	; throw(error(type_error(socket_address, Addr), socket_client_open/3))
	),
	'$client'(Address:P, _, _, Stream, Options),
	'$sock_opts'(Stream, Options).

% A Port alone connects to localhost, as in SWI. Any other atom is an address as text ('example.com:80').

socket_client_open(Addr, Stream, Options) :-
	( var(Addr) ->
		throw(error(instantiation_error, socket_client_open/3))
	; true
	),
	must_be(var, Stream),
	must_be(list, Options),
	(	'$sock_port'(Addr, P) ->
		Addr1 = localhost:P
	;	atom(Addr) ->
		Addr1 = Addr
	; throw(error(type_error(socket_address, Addr), socket_client_open/3))
	),
	'$client'(Addr1, _, _, Stream, Options),
	'$sock_opts'(Stream, Options).

% A port as an integer: an atom such as '8080' is the number it spells.

'$sock_port'(P, P) :-
	integer(P), !.
'$sock_port'(A, P) :-
	atom(A),
	catch(atom_number(A, P), _, fail),
	integer(P).



%% socket_server_open(+Addr, -ServerSocket, +Options).
%
% Open a server socket, returning a ServerSocket. Use that ServerSocket to accept incoming connections in
% `socket_server_accept/3`. Depending on the operating system
% configuration, some ports might be reserved for superusers. Address must satisfy:
%
%    `Addr = unix(Path)`.
%    `Addr = inet(Address,Port)`.
%    `Addr = Address:Port`.
%    `Addr = Port`.
%
% The following options are available:
%
%  * `udp(+Boolean)`: Socket is UDP (default is TCP)
%  * `ssl(+Boolean)`: Socket is SSL/TLS (default is normal) if TCP
%  * `keyfile(+Filename)`: Key file
%  * `certfile(+Filename)`: Certificate file
%
socket_server_open(Addr0, ServerSocket, Options) :-
	var(Addr0), !,
	Addr = Addr0,
	must_be(var, ServerSocket),
	must_be(list, Options),
	'$server'(Addr, ServerSocket, Options),
	'$sock_opts'(ServerSocket, Options).

socket_server_open(Addr0, ServerSocket, Options) :-
	Addr0 = unix(Path), !,
	must_be(var, ServerSocket),
	must_be(list, Options),
	atom(Path),
	atom_concat('unix://', Path, Addr),
	'$server'(Addr, ServerSocket, Options),
	'$sock_opts'(ServerSocket, Options).

socket_server_open(Addr0, ServerSocket, Options) :-
	Addr0 = inet(Address,Port), !,
	socket_server_open(Address:Port, ServerSocket, Options).

% A variable Port is bound to the one the system picks.

socket_server_open(Addr, ServerSocket, Options) :-
	Addr = Address:Port, !,
	must_be(var, ServerSocket),
	must_be(list, Options),
	(	atom(Address), ( var(Port) -> P = Port ; '$sock_port'(Port, P) ) ->
		true
	; throw(error(type_error(socket_address, Addr), socket_server_open/3))
	),
	'$server'(Address:P, ServerSocket, Options),
	'$sock_opts'(ServerSocket, Options).

socket_server_open(Addr0, ServerSocket, Options) :-
	must_be(var, ServerSocket),
	( integer(Addr0) ->
		( number_codes(Addr0, Codes), atom_codes(Addr1, Codes), atom_concat(':', Addr1, Addr) )
	; Addr = Addr0
	),
	'$server'(Addr, ServerSocket, Options),
	'$sock_opts'(ServerSocket, Options).



%% socket_server_accept(+ServerSocket, -Client, -Stream, +Options).
%
% Given a ServerSocket and a list of Options, accepts a incoming connection, returning data from the Client and
% a Stream to read or write data.
%
% The following options are available:
%
%  * `alias(+Alias)`: Set an alias to the stream
%  * `eof_action(+Action)`: Defined what happens if the end of the stream is reached. Values: `error`, `eof_code` and `reset`.
%  * `type(+Type)`: Type can be `text` or `binary`. Defines the type of the stream, if it's optimized for plain text
%    or just binary
%  * `timeout(+Secs)`: The stream's read timeout, as set_stream/2's. On a server opened with ssl(true) it also bounds
%    the TLS handshake as a whole, so a client that connects and says nothing, or too little, can't hold this call
%    for ever
%
% On such a server, a client whose TLS handshake fails or times out makes the call fail: accept again for the next.
%
socket_server_accept(ServerSocket, Client, Stream, Options) :-
	must_be(var, Stream),
	(	memberchk(timeout(T), Options), number(T), T > 0
	->	Ms is min(ceiling(T * 1000.0), 2147483647),
		'$accept'(ServerSocket, Stream, Ms)
	;	'$accept'(ServerSocket, Stream)
	),
	'$peer_addr'(Stream, Addr, Port),
	'$sock_opts'(Stream, Options),
	% Client is an output to unify, so a pattern such as Host:_ works; on a mismatch don't leak the stream
	(	Client = Addr:Port -> true
	;	close(Stream), fail
	).



%% socket_server_close(+ServerSocket).
%
% Stops listening on that ServerSocket. It's recommended to always close a ServerSocket once it's no longer needed
socket_server_close(ServerSocket) :-
	close(ServerSocket).



%% current_hostname(-HostName).
%
% Returns the current hostname of the computer in which Trealla Prolog is executing right now
current_host(HostName) :-
	'$current_host'(HostName).
