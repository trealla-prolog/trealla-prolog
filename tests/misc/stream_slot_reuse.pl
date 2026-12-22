% A closed stream's slot is reused at once, so a thread still using the old handle could find the next stream half
% built, a socket with no output side yet, and crash. So could a lookup by alias as another thread closed any stream:
% it read that stream's aliases as they were freed.

:- use_module(library(sockets)).

:- dynamic(done/0).

main :- current_prolog_flag(threads, true), !, stale(flush_output), stale(write), stale(close), named.
main :- maplist(said, [flush_output, write, close]), write('a name looked up as files close: ok'), nl.

said(Op) :- format("~w on a handle closed, its slot reused: ok~n", [Op]).

stale(Op) :-
	pair(C),
	close(C),
	thread_create(using(Op, C), T1, []),
	thread_create(using(Op, C), T2, []),
	(between(1, 200, _), catch((pair(X), close(X)), _, true), fail ; true),
	stop([T1, T2]),
	said(Op).

% A client whose server end is closed already. The other threads may close any of the three first.

pair(C) :-
	socket_server_open('127.0.0.1':Port, S, []),
	socket_client_open('127.0.0.1':Port, C, []),
	catch((socket_server_accept(S, _, X, []), close(X)), _, true),
	catch(close(S), _, true).

using(Op, C) :- repeat, catch(op(Op, C), _, true), done, !.

op(flush_output, C) :- flush_output(C).
op(write, C) :- write(C, x), flush_output(C).
op(close, C) :- close(C).

stop(Ts) :- assertz(done), maplist(thread_join, Ts), retractall(done).

named :-
	source(File),
	open(File, read, F, []),
	open(File, read, L, [alias(last)]),
	close(F),
	thread_create((repeat, open(File, read, G, [alias(other)]), close(G), done, !), T, []),
	(between(1, 5000, _), peek_char(last, _), fail ; true),
	stop([T]),
	close(L),
	write('a name looked up as files close: ok'), nl.

source('tests/misc/stream_slot_reuse.pl').

:- initialization(main).
