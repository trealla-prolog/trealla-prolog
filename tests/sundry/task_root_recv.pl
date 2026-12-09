% A blocking task_recv/2 outside a task runs the thread's tasks while it waits: it used to nap, so a reply from one of them never came.

:- initialization(main).

:- use_module(library(iso_ext)).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, Tmo, R) :- ( task_recv(M, [timeout(Tmo)]) -> R = M ; R = timeout ).

reply(To, M) :- task_send(To, M).
grandchild(To) :- sleep(0.02), task_send(To, from_grandchild).
middle(To) :- task_create(grandchild(To), _).
two(To) :- task_send(To, a), task_send(To, b).
spin :- task_yield, spin.

main :-
	task_self(Me),
	task_create(reply(Me, hi), _),
	recv(_, 5, R1), report(reply_from_own_task, R1, hi),
	task_create(middle(Me), _),
	recv(from_grandchild, 5, R2), report(reply_from_grandchild, R2, from_grandchild),
	task_create((sleep(0.02), reply(Me, slept)), _),
	recv(_, 5, R3), report(reply_after_sleep, R3, slept),
	task_create(two(Me), _),
	recv(b, 5, R4), ( task_recv(a) -> A = a ; A = none ), report(selective_while_running, R4-A, b-a),
	task_create(reply(Me, captured), _),
	with_output_to(string(S), (recv(M5, 5, _), write(M5))), report(inside_with_output_to, S, "captured"),
	task_create(spin, Spinner),
	get_time(T0), recv(never, 0.1, R6), get_time(T1),
	( T1 - T0 >= 0.09 -> Late = on_time ; Late = early ),
	report(timeout_beside_a_spinner, R6-Late, timeout-on_time),
	task_cancel(Spinner),
	catch(call_with_time_limit(0.1, task_recv(_, [])), E, true),
	( nonvar(E), ( E = error(time_limit_exceeded(_,_),_) ; E == time_limit_exceeded ) -> L = fired ; L = E ),
	report(time_limit_fires, L, fired),
	task_wait,
	recv(_, 0.02, R8), report(idle_timeout, R8, timeout).
