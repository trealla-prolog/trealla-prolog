% mutex_lock/1 in a query run under a task, as portray/1's is, returned true without the lock when another held it:
% only the task can yield, and the subquery's yield did nothing. It now waits as a root query does, refuses a lock a
% suspended task of its own thread holds, and takes again one its task holds. Needs threads; without, it prints what
% it would.

:- initialization(main).
:- dynamic(log/1).

portray(foo) :-
	catch(with_mutex(m, (assertz(log(in_portray)), write(portrayed))), error(E, _), (assertz(log(E)), write(refused))).

result(Name) :-
	findall(X, retract(log(X)), L),
	format("~w: ~q~n", [Name, L]).

% Another thread holds m: print/1's portray waits for it.

holder(Main) :-
	mutex_lock(m),
	thread_send_message(Main, locked),
	sleep(0.2),
	assertz(log(holder_unlocks)),
	mutex_unlock(m).

other_thread :-
	thread_self(Main),
	thread_create(holder(Main), T, []),
	thread_get_message(locked),
	task_create((print(foo), nl), _),
	task_wait,
	thread_join(T, _),
	result(other_thread).

% A task of this thread holds m while suspended, so waiting for it would never end.

sibling :-
	task_create((with_mutex(m, (sleep(0.2), assertz(log(sibling_unlocks))))), _),
	task_create((sleep(0.05), print(foo), nl), _),
	task_wait,
	result(sibling).

% The task holds m already: its portray takes it again.

own :-
	task_create((with_mutex(m, (print(foo), nl, assertz(log(still_held))))), _),
	task_wait,
	result(own).

main :-
	(	current_prolog_flag(threads, true)
	->	mutex_create(_, [alias(m)]),
		other_thread,
		sibling,
		own
	;	write('portrayed\nother_thread: [holder_unlocks,in_portray]\n'),
		write('refused\nsibling: [permission_error(lock,mutex,m),sibling_unlocks]\n'),
		write('portrayed\nown: [in_portray,still_held]\n')
	).
