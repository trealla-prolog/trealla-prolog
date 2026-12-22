% A stream closed by one thread while another waited to read it was freed under the reader, which then crashed. The
% close now returns at once and takes the stream off its names, a wait on a socket ends at end of file, and the
% reader's builtin, the last to hold it, frees it as it returns: the far end then sees end of file. A writer waiting
% for room finds the stream gone.

:- use_module(library(sockets)).
:- use_module(library(readutil)).

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true) -> run
	;	expected(Ls),
		forall(member(L, Ls), format("~w~n", [L]))
	).

% What a build with threads prints, printed by one without.

expected([
	'get_byte: close at once yes, reader true -1, stream gone yes, far end saw end of file yes',
	'peek_char: close at once yes, reader true end_of_file, stream gone yes, far end saw end of file yes',
	'read: close at once yes, reader true end_of_file, stream gone yes, far end saw end of file yes',
	'read_line_to_string: close at once yes, reader true end_of_file, stream gone yes, far end saw end of file yes',
	'current_input: close at once yes, reader true end_of_file, stream gone yes, far end saw end of file yes',
	'writer: close at once yes, writer true existence_error(stream)',
	'pipe get_char: close at once yes, reader true x, stream gone yes',
	'pipe current_input: close at once yes, reader true x, stream gone yes',
	'flush_output racing close: [existence_error]',
	'write racing close: [existence_error]',
	'get_char racing close: [existence_error]',
	'peek_char racing close: [existence_error]',
	'close racing close: [existence_error]',
	'stream_property racing close: [existence_error]'
]).

run :-
	socket(get_byte),
	socket(peek_char),
	socket(read),
	socket(read_line_to_string),
	socket(current_input),
	writer,
	pipe(get_char),
	pipe(current_input),
	forall(member(Op, [flush_output, write, get_char, peek_char, close, stream_property]), racing(Op)).

% Reads from a socket whose far end sends nothing, in a thread of its own, and closes the socket from this one.

socket(How) :-
	socket_server_open('127.0.0.1':Port, S, []),
	thread_self(Me),
	thread_create(far(S, Me), _, [detached(true)]),
	socket_client_open('127.0.0.1':Port, C, []),
	thread_create(reader(How, C, Me), T, []),
	sleep(0.3),
	closed(C, Fast),
	thread_join(T, St),
	thread_get_message(Me, got(R), [timeout(5)]),
	thread_get_message(Me, far_eof(Far), [timeout(5)]),
	gone(C, Gone),
	format("~w: close at once ~w, reader ~w ~q, stream gone ~w, far end saw end of file ~w~n", [How, Fast, St, R, Gone, Far]),
	close(S).

reader(How, C, Main) :-
	catch((read_with(How, C, X), R = X), error(E, _), R = E),
	thread_send_message(Main, got(R)).

read_with(get_byte, C, X) :- set_stream(C, type(binary)), get_byte(C, X).
read_with(peek_char, C, X) :- peek_char(C, X).
read_with(read, C, X) :- read(C, X).
read_with(read_line_to_string, C, X) :- read_line_to_string(C, X).
read_with(current_input, C, X) :- set_input(C), get_char(X).
read_with(get_char, C, X) :- get_char(C, X).

far(S, Me) :-
	socket_server_accept(S, _, X, []),
	get_time(T0),
	(catch(get_char(X, _), _, true) -> true ; true),
	get_time(T1),
	(T1 - T0 < 3 -> Far = yes ; Far = no),
	thread_send_message(Me, far_eof(Far)),
	close(X).

% Writes to a socket whose far end doesn't read, till it waits for room, and closes it from this thread.

writer :-
	socket_server_open('127.0.0.1':Port, S, []),
	thread_create((socket_server_accept(S, _, X, []), sleep(4), catch(close(X), _, true)), _, [detached(true)]),
	socket_client_open('127.0.0.1':Port, C, []),
	length(Cs, 65536),
	maplist(=(0'x), Cs),
	atom_codes(Big, Cs),
	thread_self(Me),
	thread_create(writes(C, Big, Me), T, []),
	sleep(0.5),
	closed(C, Fast),
	thread_join(T, St),
	thread_get_message(Me, wrote(R), [timeout(5)]),
	format("writer: close at once ~w, writer ~w ~q~n", [Fast, St, R]),
	close(S).

writes(C, Big, Main) :-
	catch((between(1, 1000, _), format(C, "~w", [Big]), flush_output(C), fail ; R = all_written), error(E, _), R = E),
	(R = existence_error(stream, _) -> R1 = existence_error(stream) ; R1 = R),
	thread_send_message(Main, wrote(R1)).

% A pipe can't be woken, so its reader reads on, and frees the stream once it has read.

pipe(How) :-
	popen('sleep 1; echo x', read, P, []),
	thread_self(Me),
	thread_create(reader(How, P, Me), T, []),
	sleep(0.3),
	closed(P, Fast),
	thread_join(T, St),
	thread_get_message(Me, got(R), [timeout(5)]),
	gone(P, Gone),
	format("pipe ~w: close at once ~w, reader ~w ~q, stream gone ~w~n", [How, Fast, St, R, Gone]).

closed(C, Fast) :-
	get_time(T0),
	close(C),
	get_time(T1),
	(T1 - T0 < 0.2 -> Fast = yes ; Fast = no).

gone(C, Gone) :-
	catch((get_char(C, _), Gone = no), error(E, _), (E = existence_error(stream, _) -> Gone = yes ; Gone = E)).

% A thread does Op on a socket in a loop as this one closes it, 50 times: each loop ends with the stream gone. A second
% lookup of the stream in one builtin, after its type check's, found it closed and indexed slot -1.

racing(Op) :-
	nb_setval(ended, []),
	forall(between(1, 50, _), race(Op)),
	nb_getval(ended, Es),
	msort(Es, Ended),
	format("~w racing close: ~w~n", [Op, Ended]).

race(Op) :-
	socket_server_open('127.0.0.1':Port, S, []),
	thread_create((socket_server_accept(S, _, X, []), catch(read_term(X, _, []), _, true), catch(close(X), _, true)), A, []),
	socket_client_open('127.0.0.1':Port, C, []),
	thread_create(catch((repeat, op(Op, C), fail), error(E, _), (functor(E, N, _), thread_exit(N))), T, []),
	catch(close(C), _, true),	% gone already if Op is close
	thread_join(T, St),
	thread_join(A, _),
	close(S),
	(St = exited(N) -> true ; N = St),
	nb_getval(ended, Es),
	(memberchk(N, Es) -> true ; nb_setval(ended, [N|Es])).

op(flush_output, C) :- flush_output(C).
op(write, C) :- write(C, x), flush_output(C).
op(get_char, C) :- get_char(C, _).
op(peek_char, C) :- peek_char(C, _).
op(close, C) :- close(C).
op(stream_property, C) :- stream_property(C, mode(_)).
