% A reply that comes after actor_call/4 has timed out is dropped on sending, as Erlang drops one sent to a call's
% deactivated alias, so it never reaches the caller's mailbox; a second reply sent after the call returned is too.

:- initialization(main).
:- use_module(library(actors)).

slow :- actor_recv(M), ( M = '$call'(From, Req) -> sleep(0.1), actor_reply(From, re(Req)) ; true ), slow.
twice :- actor_recv('$call'(From, Req)), actor_reply(From, re(Req)), actor_recv(go), actor_reply(From, again(Req)),
	twice.

late(Opts, R/X) :-
	actor_spawn(slow, S, Opts),
	catch(actor_call(S, ping, _, 0.02), error(timeout_error(actor_call, _), _), true),
	( task_recv(Y, [timeout(0.3)]) -> R = late(Y) ; R = none ),
	actor_call(S, pong, X, 2),
	actor_exit(S, kill).

dup(R/X) :-
	actor_spawn(twice, S),
	actor_call(S, a, X),
	actor_send(S, go),
	( task_recv(Y, [timeout(0.1)]) -> R = got(Y) ; R = none ),
	actor_exit(S, kill).

main :-
	late([], A), write(task:A), nl,
	( current_prolog_flag(threads, true) -> late([thread(true)], B) ; B = none/re(pong) ),
	write(thread:B), nl,
	dup(C), write(second_reply:C), nl.
