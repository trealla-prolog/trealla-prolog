% await/2 waited for ever on a future whose goal threw, called halt/0 or was cancelled. It raises the ball now, as in Tau
% Prolog, and fails for the others. future_cancel/1 before the task had started cancelled another task or none.

:- use_module(library(concurrent)).
:- initialization(main).

t(G) :- catch((G -> true ; write(no)), E, (write(ball(E)))), nl.

cyclic :- X = f(X), throw(X).

main :-
	t((future(X1, X1 = 1, F1), await(F1, V1), write(V1))),
	t((future(X2, throw(foo), F2), await(F2, V2), write(V2-X2))),
	t((future(X3, atom_length(_, X3), F3), await(F3, V3), write(V3))),
	t((future(X4, (sleep(0.01), throw(late(X4))), F4), catch(await(F4, _), late(_), write(caught)))),
	t((future(_, fail, F5), await(F5, _))),
	t((future(_, halt, F6), await(F6, _))),
	t((future(_, cyclic, F7), await(F7, _))),
	t((future(X8, (future(Y8, throw(inner), G8), await(G8, X8), Y8 = X8), F8), await(F8, _))),
	% once raised it is gone, and the future is done
	t((future(_, throw(a), F9), catch(await(F9, _), a, true), future_done(F9), await(F9, _))),
	any,
	all,
	cancel.

any :-
	t((future(_, throw(a), A1), future(Y1, Y1 = 2, B1), future_any([A1,B1], F1), await(F1, V1), write(V1))),
	t((future(_, throw(a), A2), future(_, throw(b), B2), future_any([A2,B2], F2), await(F2, _))),
	t((future(_, fail, A3), future(_, throw(b), B3), future_any([A3,B3], F3), await(F3, _))),
	t((future(_, fail, A4), future(_, fail, B4), future_any([A4,B4], F4), await(F4, _))).

all :-
	t((future(X1, X1 = 1, A1), future(Y1, Y1 = 2, B1), future_all([A1,B1], F1), await(F1, V1), write(V1))),
	t((future(X2, X2 = 1, A2), future(_, throw(b), B2), future_all([A2,B2], F2), await(F2, _))).

cancel :-
	% before its task has run at all
	t((future(X1, (write(ran), X1 = 1), F1), future_cancel(F1), await(F1, _))),
	% another task is left alone
	t((task_call(other), future(_, true, F2), future_cancel(F2), drain)),
	% while it sleeps, and its cleanup runs
	t((future(_, setup_call_cleanup(true, sleep(5), write(cleaned)), A3), future(Y3, (sleep(0.01), Y3 = 2), B3),
		await(B3, V3), write(V3), future_cancel(A3), \+ await(A3, _), drain)),
	% a finished one keeps its result
	t((future(X4, X4 = 1, A4), future(_, sleep(0.01), B4), await(B4, _), future_cancel(A4), await(A4, V4), write(V4))),
	t((future(_, sleep(5), A5), future(_, sleep(5), B5), future_all([A5,B5], F5), future_cancel(F5), future_done(F5), write(cancelled))),
	t((future(_, sleep(5), A6), future(_, sleep(5), B6), future_any([A6,B6], F6), (future_done(F6) -> true ; write(pending)),
		future_cancel(F6), \+ await(F6, _), write(-cancelled))).

other :- write(other).

% A future's end releases task_wait/0 with the other tasks still to run.
drain :- task_wait, task_wait, task_wait.
