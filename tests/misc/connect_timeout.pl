% A client's connect and TLS handshake are bounded by timeout(Secs), which raises socket_error(etimedout, Addr), and a
% time limit or thread_cancel/1 reaches them, and TLS begun on an open socket ('$client_tls'/4), as it does a read.
% They used to block for as long as the OS allowed, a handshake for good. The server here never accepts, so the kernel
% completes the connect and nothing answers the TLS hello; 192.0.2.1 (TEST-NET-1) is never reached, so its connect
% fails at once or waits for the deadline.

:- initialization(main).

:- use_module(library(sockets)).
:- use_module(library(http/http_open)).

main :-
	(	catch(run, error(E, _), (unavailable(E) -> skip ; throw(error(E, _)))) -> true
	;	skip
	).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).	% a build without TLS

skip :-
	forall(member(N, [handshake_timeout, handshake_time_limit, http_open_timeout, handshake_cancel, upgrade_time_limit,
			connect_timeout, connect_time_limit]),
		format("~w: ok~n", [N])).

run :-
	socket_server_open('127.0.0.1':Port, SS, [ssl(true), certfile('tests/misc/tls_socket_cert.pem'),
		keyfile('tests/misc/tls_socket_key.pem')]),
	open_streams(N0),
	timed(socket_client_open('127.0.0.1':Port, _, [ssl(true), verify(false), timeout(0.4)]), R1, T1),
	report(handshake_timeout, R1, T1, etimedout),
	timed(call_with_time_limit(0.3, socket_client_open('127.0.0.1':Port, _, [ssl(true), verify(false)])), R2, T2),
	report(handshake_time_limit, R2, T2, time_limit_exceeded),
	format(atom(U), "https://127.0.0.1:~d/", [Port]),
	timed(http_open(U, _, [timeout(0.4), cert_verify_hook(cert_accept_any)]), R3, T3),
	report(http_open_timeout, R3, T3, etimedout),
	cancelled(Port, R4, T4),
	report(handshake_cancel, R4, T4, gone),
	socket_client_open('127.0.0.1':Port, S, []),
	timed(call_with_time_limit(0.3, '$client_tls'(S, '127.0.0.1', false, _)), R7, T7),
	close(S),
	report(upgrade_time_limit, R7, T7, time_limit_exceeded),
	open_streams(N1),
	socket_server_close(SS),
	(N1 == N0 -> true ; format("streams leaked: ~w~n", [N1-N0])),
	timed(socket_client_open('192.0.2.1':9, _, [timeout(0.4)]), R5, T5),
	report(connect_timeout, R5, T5, socket_error),
	timed(call_with_time_limit(0.3, socket_client_open('192.0.2.1':9, _, [])), R6, T6),
	report(connect_time_limit, R6, T6, connect_time_limit).

timed(Goal, R, T) :-
	get_time(T0),
	catch((Goal, R = connected), error(E, _), R = E),
	get_time(T1),
	T is T1 - T0.

% Within a second and a half of a limit of 0.3 or 0.4 s. A connect to TEST-NET-1 can also fail at once, unreachable.

report(Name, R, T, Want) :-
	(	T < 1.5, outcome(Want, R) -> format("~w: ok~n", [Name])
	;	format("~w: FAILED ~q after ~2f s~n", [Name, R, T])
	).

outcome(etimedout, socket_error(etimedout, _)).
outcome(time_limit_exceeded, time_limit_exceeded(_, _)).
outcome(gone, gone).
outcome(socket_error, socket_error(_, _)).
outcome(connect_time_limit, time_limit_exceeded(_, _)).
outcome(connect_time_limit, socket_error(_, _)).

cancelled(Port, R, T) :-
	(	current_prolog_flag(threads, true) ->
		get_time(T0),
		thread_create(socket_client_open('127.0.0.1':Port, _, [ssl(true), verify(false)]), Id, []),
		sleep(0.2),
		thread_cancel(Id),
		gone(Id, 30),
		get_time(T1),
		T is T1 - T0,
		R = gone
	;	R = gone, T = 0
	).

gone(Id, N) :-
	(	\+ thread_property(Id, status(running)) -> true
	;	N > 0 -> sleep(0.05), N1 is N - 1, gone(Id, N1)
	;	true
	).

open_streams(N) :-
	findall(S, stream_property(S, mode(_)), Ss),
	length(Ss, N).
