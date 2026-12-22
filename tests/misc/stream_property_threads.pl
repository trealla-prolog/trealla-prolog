% stream_property/2 kept its answers in facts every thread shared, and read other threads' streams as they were closed,
% so two threads listing, or one as another opened and closed streams, crashed. Nor does it wait for a stream another
% thread is waiting to read.

:- use_module(library(sockets)).

:- dynamic(done/0).

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true) ->
		beside(listing, lister), beside(files, file), beside(sockets, socket), reading
	;	forall(member(W, [listing, files, sockets, 'a waiting read']), said(W))
	).

said(W) :- format("listed beside ~w: ok~n", [W]).

beside(W, G) :-
	thread_create(looping(G, a), T1, []),
	thread_create(looping(G, b), T2, []),
	(between(1, 200, _), \+ list, format("listed beside ~w: a standard stream was missed~n", [W]) ; true),
	assertz(done),
	thread_join(T1), thread_join(T2),
	retractall(done),
	said(W).

looping(G, Name) :- repeat, \+ \+ call(G, Name), done, !.

lister(_) :- (list -> true ; true).
file(Name) :- open('tests/misc/stream_property_threads.pl', read, S, [alias(Name)]), close(S).
socket(_) :- socket_server_open('127.0.0.1':_, S, []), close(S), sleep(0.001).

% The standard streams are always there, once each

list :-
	Std = [user_input, user_output, user_error],
	findall(A, (stream_property(_, alias(A)), memberchk(A, Std)), Std),
	findall(M, (stream_property(S, P), P = alias(A), memberchk(A, Std), stream_property(S, mode(M))), [read, append, append]).

% A read of a pipe nothing has been written to

reading :-
	process_create(path(cat), [], [stdin(pipe(In)), stdout(pipe(Out)), process(Pid)]),
	thread_create(get_char(Out, _), T, []),
	sleep(0.2),
	get_time(T0),
	list,
	get_time(T1),
	(T1 - T0 < 1 -> said('a waiting read') ; writeln('waited for the read')),
	write(In, x), close(In),
	thread_join(T),
	close(Out),
	process_wait(Pid, _).
