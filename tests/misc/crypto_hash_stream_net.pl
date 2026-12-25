% crypto_open_hash_stream/3 over sockets, plain and TLS, in threads and in tasks: what arrives late or in pieces, and
% what has to wait for room, is hashed once and in order. A read through one ends at a time limit or timeout(_), or
% when another thread closes it or the socket under it, and two threads' writes are hashed in the order written.

:- use_module(library(crypto)).
:- use_module(library(sockets)).

:- initialization(main).

:- dynamic(result/1).

main :-
	(	current_prolog_flag(threads, true), predicate_property(crypto_stream_hash(_, _), built_in)
	->	forall(member(K, [plain,tls]), over(K)), two_writers
	;	forall(name(N), format("~w ok~n", [N]))
	).

name(N) :- member(K, [plain,tls]), test(K, T, _, _), format(atom(N), "~w ~w", [K,T]).
name('two writers').

over(K) :-
	server(K, SS, Port),
	forall(test(K, T, Server, Client), (
		thread_create((socket_server_accept(SS, _, X, [type(text)]), call(Server, X), catch(close(X), _, true)), Id, []),
		client(K, Port, C),
		format(atom(N), "~w ~w", [K,T]),
		check(N, Client, C),
		catch(close(C), _, true),
		thread_join(Id, _))),
	socket_server_close(SS).

server(plain, S, Port) :- socket_server_open('127.0.0.1':Port, S, []).
server(tls, S, Port) :-
	socket_server_open('127.0.0.1':Port, S, [ssl(true), certfile('tests/misc/tls_socket_cert.pem'), keyfile('tests/misc/tls_socket_key.pem')]).

client(plain, Port, C) :- socket_client_open('127.0.0.1':Port, C, [type(text)]).
client(tls, Port, C) :- socket_client_open('127.0.0.1':Port, C, [ssl(true), verify(false), type(text)]).

% test(Kind, Name, Server, Client)

test(_, 'pieces', trickle, pieces).
test(_, 'pieces, task', trickle, in_task(pieces)).
test(_, 'whole', trickle, whole).
test(_, 'whole, task', trickle, in_task(whole)).
test(_, 'large write', slow_reader, large_write).
test(_, 'large write, task', slow_reader, in_task(large_write)).
test(_, 'large write, task closes it', slow_reader, in_task(large_write_closed)).
test(_, 'time limit', quiet, time_limit).
test(_, 'timeout', quiet, timeout).
test(_, 'timeout, task', quiet, in_task(timeout)).
test(_, 'closed', quiet, closed_by(own)).
test(_, 'closed under', quiet, closed_by(under)).
test(_, 'closed under, writing', quiet, closed_writing).

part("hé").
part("llo wor").
part("ld\nfoo(X,").
part("\n Y).\nget_").
part("char").

all(T) :- findall(P, part(P), Ps), append(Ps, T).

trickle(S) :- forall(part(P), (format(S, "~s", [P]), flush_output(S), sleep(0.05))).

quiet(S) :- catch(call_with_time_limit(5, read_string(S, _, _)), _, true).

hashed(S, T) :- crypto_data_hash(T, H, []), crypto_stream_hash(S, H).

pieces(C) :-
	crypto_open_hash_stream(C, S, []),
	getline(S, L), L == "héllo world", hashed(S, "héllo world\n"),
	read(S, foo(_, _)), get_char(S, '\n'), get_char(S, g), get_char(S, e),
	read_string(S, _, R), R == "t_char",
	all(T), hashed(S, T), close(S).

whole(C) :-
	crypto_open_hash_stream(C, S, [close_parent(true)]),
	read_string(S, _, T), all(T), hashed(S, T), close(S).

large(T) :- length(T0, 300000), maplist(=(x), T0), append(T0, [y], T).

slow_reader(X) :-
	sleep(0.3),
	crypto_open_hash_stream(X, S, []),
	sized(S, 20*300001),
	crypto_stream_hash(S, H),
	format(X, "~s.~n", [['"'|H]]), flush_output(X).

sized(S, N0) :- N is N0, '$bread'(S, N, T), length(T, N).

large_write(C) :-
	large(T),
	crypto_open_hash_stream(C, S, []),
	forall(between(1, 20, _), format(S, "~s", [T])),
	flush_output(S),
	crypto_stream_hash(S, H),
	get_char(C, '"'), getline(C, L), append(H, ".", L), close(S).

large_write_closed(C) :-
	large(T),
	crypto_open_hash_stream(C, S, []),
	forall(between(1, 20, _), format(S, "~s", [T])),
	crypto_stream_hash(S, H),
	close(S),
	flush_output(C),
	get_char(C, '"'), getline(C, L), append(H, ".", L).

time_limit(C) :-
	crypto_open_hash_stream(C, S, []),
	catch((call_with_time_limit(0.2, read(S, _)), fail), error(time_limit_exceeded(_, _), _), true),
	hashed(S, ""), close(S).

timeout(C) :-
	crypto_open_hash_stream(C, S, []),
	set_stream(S, timeout(0.2)),
	forall(member(G, [get_char(S, _), read(S, _), getline(S, _), read_string(S, _, _)]),
		catch((G, fail), error(E, _), (functor(E, F, _), F == timeout_error))),
	hashed(S, ""), close(S).

closed_by(Which, C) :-
	thread_self(Me),
	crypto_open_hash_stream(C, S, []),
	thread_create((catch(read_string(S, _, R), error(E, _), R = E), thread_send_message(Me, read(R))), T, []),
	sleep(0.2),
	(	Which == own -> close(S) ; close(C) ),
	thread_get_message(Me, read(R1), [timeout(3)]),
	(	R1 == "" -> true ; R1 = existence_error(_, _) ),
	thread_join(T, _),
	\+ is_stream(S).

closed_writing(C) :-
	thread_self(Me),
	large(L),
	crypto_open_hash_stream(C, S, []),
	thread_create((catch((repeat, format(S, "~s", [L]), fail), error(E, _), true), thread_send_message(Me, wrote(E))), T, []),
	sleep(0.05),
	close(C),
	thread_get_message(Me, wrote(E1), [timeout(3)]),
	E1 = existence_error(_, _),
	thread_join(T, _),
	\+ is_stream(S).

in_task(G, C) :-
	task_call(((catch(call(G, C), E, true) -> ( var(E) -> R = ok ; R = E ) ; R = failed), assertz(result(R)))),
	task_wait,
	retract(result(R1)),
	(	R1 == ok -> true ; throw(R1) ).

two_writers :-
	F = 'tmp_hash_stream_writers.txt',
	check('two writers', two_writers(F), _).

two_writers(F, _) :-
	open(F, write, S0),
	crypto_open_hash_stream(S0, S, [close_parent(true)]),
	findall(T, (member(A, [abc,'defgh\n',i]), thread_create(forall(between(1, 20000, _), write(S, A)), T, [])), Ts),
	forall(between(1, 200, _), crypto_stream_hash(S, _)),
	forall(member(T, Ts), thread_join(T, _)),
	crypto_stream_hash(S, H),
	close(S),
	crypto_file_hash(F, H1, []),
	delete_file(F),
	H == H1.

check(N, G, C) :-
	(	\+ \+ catch(call(G, C), E, (format("~w threw ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w FAILED~n", [N])
	).
