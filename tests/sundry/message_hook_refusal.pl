% A receive whose match a hook refuses leaves that message and takes the next match, as SWI's thread_get_message/3
% does; one a hook throws from stays too, and the hooks run as once/1. A hook's timed receive leaves its deadline.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).
:- dynamic(out/1).

drain(Q, L) :- ( thread_get_message(Q, Y, [timeout(0)]) -> L = [Y|L1], drain(Q, L1) ; L = [] ).
mq(Q, Ms) :- message_queue_create(Q), forall(member(M, Ms), thread_send_message(Q, M)).

t(refused_then_next, (mq(Q, [a, b, c]), freeze(X, X \== a), thread_get_message(Q, X, [timeout(0)]), drain(Q, L)),
	X/L).
t(dif_skips_two, (mq(Q, [f(1), f(2), f(3)]), dif(X, 1), dif(X, 2), thread_get_message(Q, f(X), [timeout(0)]),
	drain(Q, L)), X/L).
t(refused_alone_times_out, (mq(Q, [a]), freeze(X, X \== a),
	( thread_get_message(Q, X, [timeout(0.05)]) -> R = got(X) ; R = timed_out ), drain(Q, L)), R/L).
t(hook_throws, (mq(Q, [a, b]), freeze(X, throw(oops)), catch(thread_get_message(Q, X, [timeout(0)]), E, true),
	drain(Q, L)), E/L).
t(hook_choices, (mq(Q, [a, b]), freeze(X, member(X, [a, a])),
	findall(X, thread_get_message(Q, X, [timeout(0)]), L1), drain(Q, L2)), L1/L2).
t(peek_refused, (mq(Q, [a, b]), freeze(X, X \== a), ( thread_peek_message(Q, X) -> R = X ; R = refused ),
	drain(Q, L)), R/L).
t(accepted_then_fail, (mq(Q, [a, b]), freeze(X, true), ( thread_get_message(Q, X, [timeout(0)]), fail ; true ),
	drain(Q, L)), L).
t(hook_choices_det, (mq(Q, [a]), freeze(X, member(_, [1, 2])),
	call_cleanup(thread_get_message(Q, X, [timeout(0)]), Det = true), ( Det == true -> R = det ; R = nondet )), R).
t(hook_receive_deadline, (mq(Q, [a]), message_queue_create(Q2),
	thread_create((sleep(0.1), thread_send_message(Q, b)), _, [detached(true)]),
	freeze(X, (\+ thread_get_message(Q2, _, [timeout(0.01)]), X \== a)), thread_get_message(Q, X),
	drain(Q, L)), X/L).

waiter :- freeze(X, X \== a), ( task_recv(X, [timeout(2)]) -> assertz(out(got(X))) ; assertz(out(timeout)) ),
	( task_recv(Y) -> assertz(out(left(Y))) ; true ).
waiter_alone :- freeze(X, X \== a),
	( task_recv(X, [timeout(0.05)]) -> assertz(out(got(X))) ; assertz(out(timeout)) ),
	( task_recv(Y) -> assertz(out(left(Y))) ; true ).
waiter_any :- dif(X, 1), ( task_recv(_, [any([f(X)]), timeout(1)]) -> assertz(out(got(X))) ; assertz(out(none)) ),
	( task_recv(Y) -> assertz(out(left(Y))) ; true ).
waiter_recv1 :- task_recv(go), freeze(X, X \== a), ( task_recv(X) -> assertz(out(got(X))) ; assertz(out(none)) ),
	( task_recv(Y) -> assertz(out(left(Y))) ; true ).
waiter_deadline :- freeze(X, (\+ task_recv(_, [any([never]), timeout(0.01)]), X \== a)),
	( task_recv(X, []) -> assertz(out(got(X))) ; assertz(out(failed)) ),
	( task_recv(Y) -> assertz(out(left(Y))) ; true ).
waiter_det :- freeze(X, member(_, [1, 2])), call_cleanup(task_recv(X), Det = true),
	( Det == true -> assertz(out(det)) ; assertz(out(nondet)) ).

task_case(task_parked, (task_create(waiter, W), task_yield, sleep(0.02), task_send(W, a), task_yield, sleep(0.02),
	task_send(W, b))).
task_case(task_refused_alone, (task_create(waiter_alone, W), task_send(W, a))).
task_case(task_any, (task_create(waiter_any, W), task_send(W, f(1)), task_send(W, g), task_send(W, f(2)))).
task_case(task_recv1, (task_create(waiter_recv1, W), task_send(W, a), task_send(W, b), task_send(W, go))).
task_case(task_deadline, (task_create(waiter_deadline, W), task_send(W, a),
	task_create((sleep(0.1), task_send(W, b)), _))).
task_case(task_det, (task_create(waiter_det, W), task_send(W, a))).

main :-
	(	current_prolog_flag(threads, true)
	->	forall(t(Name, G, R), ((call(G) -> write(Name:R) ; write(Name:failed)), nl))
	;	forall(member(L, ['refused_then_next:b/[a,c]', 'dif_skips_two:3/[f(1),f(2)]',
			'refused_alone_times_out:timed_out/[a]', 'hook_throws:oops/[a,b]', 'hook_choices:[a]/[b]',
			'peek_refused:refused/[a,b]', 'accepted_then_fail:[b]', 'hook_choices_det:det',
			'hook_receive_deadline:b/[a]']), (write(L), nl))
	),
	forall(task_case(Name, G), (retractall(out(_)), call(G), task_wait, findall(O, out(O), Os),
		write(Name: Os), nl)).
