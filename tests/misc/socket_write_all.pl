% Every way of writing to a socket with no room for it, from a task and from a thread: all of the text arrives, once.
% A task's write/2 and format/2 raised existence_error, and what a full socket took was lost, or sent twice. A TLS one
% held up every other task, so these hung, their far ends being tasks too.
% The same lines come out where there are no threads, the thread's part being a task's there, or no TLS.

:- use_module(library(sockets)).
:- use_module(library(lists)).
:- initialization(main).

:- dynamic(fact/2).
:- dynamic(kind/1).
fact(1, abc).
fact(X, Y) :- fact(Y, X), \+ X = "text".

w(write, S, I, B) :- write(S, f(I,B)).
w(writeln, S, I, B) :- writeln(S, f(I,B)).
w(print, S, I, B) :- print(S, f(I,B)).
w(writeq, S, I, B) :- writeq(S, f(I,'A b',B)).
w(write_canonical, S, I, B) :- write_canonical(S, f(I,[a,b],B)).
w(write_term, S, I, B) :- write_term(S, f(I,'A b',B), [quoted(true)]).
w(format, S, I, B) :- format(S, "~w ~a~n", [I,B]).
w(portray_clause, S, I, B) :- portray_clause(S, (f(I,B) :- a, b)).
w(tab, S, _, _) :- tab(S, 3000).
w(put_chars, S, I, _) :- format(string(T), "~`xt~d~3000|", [I]), '$put_chars'(S, T).
w(piece, S, I, _) :- format(string(T), "~`yt~d~700|", [I]), '$put_chars'(S, T).
w(nl, S, _, _) :- nl(S).
w(put_char, S, I, _) :- ( between(1, 300, J), C is 0'a + (I+J) mod 26, char_code(Ch, C), put_char(S, Ch), fail ; true ).
w(put_code, S, I, _) :- ( between(1, 300, J), C is 0'A + (I+J) mod 26, put_code(S, C), fail ; true ).
w(current, S, I, B) :- current_output(O), set_output(S), write(f(I,B)), nl, format("~a~w~n", [B,I]), listing(fact/2), set_output(O).

all([write, writeln, print, writeq, write_canonical, write_term, format, portray_clause, tab, put_chars, nl, put_char, put_code, current]).

writers(S, Ws, Rounds, B) :- between(1, Rounds, I), member(W, Ws), \+ once(w(W, S, I, B)), !, throw(failed(W)).
writers(_, _, _, _).

% N of a character, as an atom and as a string, both packed

big(N, C, Atom, Str) :- format(atom(Atom), "~*c", [N,C]), format(string(Str), "~*c", [N,C]).

pair(C, X) :- kind(tls), threads, tls_server(P, S), !, tls_pair(P, S, C, X).
pair(C, X) :- socket_server_open('127.0.0.1':P, S, []), socket_client_open('127.0.0.1':P, C, []), socket_server_accept(S, _, X, []), close(S).

tls_server(P, S) :-
	catch(socket_server_open('127.0.0.1':P, S, [ssl(true), certfile('tests/misc/tls_socket_cert.pem'), keyfile('tests/misc/tls_socket_key.pem')]),
		error(E, _), (unavailable(E), fail)).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).

tls_pair(P, S, C, X) :-
	thread_self(Me),
	thread_create(( socket_client_open('127.0.0.1':P, C0, [ssl(true), verify(false)]), thread_send_message(Me, client(C0)) ), T, []),
	socket_server_accept(S, _, X, []), thread_get_message(Me, client(C)), thread_join(T, _), close(S).

threads :- current_prolog_flag(threads, true).

say(What, G) :- kind(K), write(K), write(', '), write(What), write(': '), ( catch(G, E, (print(E), nl)) -> true ; write(failed), nl ).

same(Got, Text) :- Got == Text, !, write('all of it, once'), nl.
same(Got, Text) :- length(Got, N), length(Text, M), write(got(N, of(M))), nl.

caught(G, R) :- catch(( call(G) -> R = ok ; R = failed ), E, ( E = error(T, _) -> functor(T, R, _) ; R = E )).

every(Who, Ws, Rounds) :-
	big(4000, 0'x, B, _),
	with_output_to(string(Text), ( current_output(O), writers(O, Ws, Rounds, B) )),
	pair(C, X),
	Write = ( caught(writers(C, Ws, Rounds, B), R), close(C), ( R == ok -> true ; write(R), write(' ') ) ),
	Read = ( sleep(0.3), '$bread'(X, _, Got), close(X), same(Got, Text) ),
	(	Who == thread, threads -> thread_create(Read, T, []), call(Write), thread_join(T, _)
	;	task_call(Write), task_call(Read), task_wait
	).

% two tasks write one stream: whatever the order, both texts are all there

two :-
	big(5000000, 0'a, A, _), pair(C, X), bb_put(left, 2),
	Done = ( bb_get(left, N0), N is N0-1, bb_put(left, N), ( N =:= 0 -> close(C) ; true ) ),
	task_call(( write(C, A), Done )), task_call(( format(C, "~a", [A]), Done )),
	task_call(( sleep(0.3), '$bread'(X, _, Got), close(X), length(Got, L), write(L), nl )), task_wait.

% each writes its own current output, which the other changes while it waits

current :-
	big(5000000, 0'a, A, As), big(5000000, 0'b, B, Bs), pair(C, X), pair(D, Y), current_output(O),
	task_call(( set_output(C), write(A), close(C) )), task_call(( set_output(D), write(B), close(D) )),
	task_call(( sleep(0.3), set_output(O), '$bread'(X, _, GotX), same(GotX, As), '$bread'(Y, _, GotY), same(GotY, Bs) )),
	task_wait.

% a write given up on is not what the task's next write sends, nor does closing its stream wait

limit :-
	big(9000000, 0'a, A, _), pair(C, _), pair(D, Y),
	task_call(( caught(call_with_time_limit(0.3, write(C, A)), R), write(R), write(', then '), write(D, hello), nl(D), close(D), close(C) )),
	task_wait, getline(Y, L), format("~s~n", [L]).

closed :-
	big(9000000, 0'a, A, _), pair(C, _),
	task_call(( caught(write(C, A), R), write(R), nl )), task_call(( sleep(0.3), close(C), pair(_, _) )), task_wait.

% the whole of a request goes before its reply is waited for

reply :-
	big(9000000, 0'a, A, _), pair(C, X),
	task_call(( sleep(0.3), getline(X, L), length(L, N), format(X, "~d~n", [N]) )),
	task_call(( write(C, A), nl(C), getline(C, L), format("~s~n", [L]) )), task_wait.

main :- run(plain), run(tls).

run(K) :-
	retractall(kind(_)), assertz(kind(K)), all(Ws),
	say('every writer, from a task', every(task, Ws, 200)),
	say('every writer, from a thread', every(thread, Ws, 200)),
	say('many pieces, from a task', every(task, [piece], 12000)),
	say('many pieces, from a thread', every(thread, [piece], 12000)),
	say('two tasks, one stream', two),
	say('two tasks, two current outputs', current),
	say('a time limit', limit),
	say('closed by another task', closed),
	say('a long request and its reply', reply).
