:- initialization(main).
:- use_module(library(actors/webnodes)).
:- use_module(library(http/websocket)).

% Refusals close their WebSocket, once each, while another thread opens and reads streams, which take the numbers just freed.

ended(0) :- !.
ended(N) :- open_string("", S), ws_open(S, WS, [mode(server)]), webnodes:end(WS, known(a, b)), N1 is N-1, ended(N1).

reading(0, B, B) :- !.
reading(N, B0, B) :-
	(	catch(setup_call_cleanup(open_string("t(1) .", S), read_term(S, T, []), close(S)), _, fail), T == t(1) -> B1 = B0
	;	B1 is B0+1
	),
	N1 is N-1, reading(N1, B1, B).

main :-
	current_prolog_flag(threads, true),
	!,
	thread_create(ended(20000), T, []),
	reading(60000, 0, B),
	thread_join(T, R),
	write(refusals(R)), nl, write(reads_lost(B)), nl.

% Without threads, the same lines.

main :- write(refusals(true)), nl, write(reads_lost(0)), nl.
