% One TLS connection used by two threads at each end, one reading while the other writes: a session may be in one
% thread at a time, and reads took no lock, so this crashed or hung in the TLS library.
% The same lines come out where there are no threads, or no TLS.

:- use_module(library(sockets)).
:- initialization(main).

main :-
	(	current_prolog_flag(threads, true), server(P, S) -> forall(how(H), both_ways(H, P, S)), close(S)
	;	forall(how(H), arrived(H, 0))
	).

how(getline).
how(get_char).
how(read_term).

server(P, S) :-
	catch(socket_server_open('127.0.0.1':P, S, [ssl(true), certfile('tests/misc/tls_socket_cert.pem'), keyfile('tests/misc/tls_socket_key.pem')]),
		error(E, _), (unavailable(E), fail)).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).

both_ways(H, P, S) :-
	thread_self(Me),
	thread_create(( socket_client_open('127.0.0.1':P, C0, [ssl(true), verify(false)]), thread_send_message(Me, client(C0)) ), T, []),
	socket_server_accept(S, _, X, []), thread_get_message(client(C)), thread_join(T, _),
	lines(H, N),
	findall(I, ( member(G, [writes(C, N, 0'a), reads(H, X, N, 0'a, Me), writes(X, N, 0'b), reads(H, C, N, 0'b, Me)]), thread_create(G, I, []) ), Is),
	forall(member(I, Is), ( thread_join(I, R), ( R == true -> true ; print(R), nl ) )),
	thread_get_message(bad(B1)), thread_get_message(bad(B2)), Bad is B1+B2,
	arrived(H, Bad), close(C), close(X).

arrived(H, Bad) :- ( Bad =:= 0 -> R = 'all arrived' ; R = Bad/wrong ), format("both ways at once, ~w: ~w~n", [H, R]).

% Lines of 2000, which read_term/2 takes as an atom each

lines(getline, 5000).
lines(get_char, 100).
lines(read_term, 1500).

line(Ch, L) :- format(atom(L), "~*c", [1999, Ch]).

writes(S, N, Ch) :- line(Ch, L), forall(between(1, N, _), format(S, "~a.~n", [L])), flush_output(S).

reads(H, S, N, Ch, Me) :- line(Ch, L), findall(x, ( between(1, N, _), \+ takes(H, S, L) ), Bad), length(Bad, B), thread_send_message(Me, bad(B)).

takes(getline, S, L) :- getline(S, Cs), atom_concat(L, '.', L1), atom_chars(L1, Cs).
takes(read_term, S, L) :- read_term(S, T, []), T == L.
takes(get_char, S, L) :- atom_concat(L, '.\n', L1), atom_chars(L1, Cs), chars(Cs, S).

chars([], _).
chars([C|Cs], S) :- get_char(S, C), chars(Cs, S).
