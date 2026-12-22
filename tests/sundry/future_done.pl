% future_done/1 on a future_all/2 future called it done with one still running, and on a future_any/2 future looped when
% none was done.

:- use_module(library(concurrent)).
:- initialization(main).

done(F) :- future_done(F) -> write(done) ; write(pending).

main :-
	future(X, X = 1, A), future(Y, (sleep(0.02), Y = 2), B),
	future_all([A,B], All), future_any([A,B], Any),
	done(All), write(-), done(Any), nl,
	await(A, _),
	done(All), write(-), done(Any), nl,
	await(B, _),
	done(All), write(-), done(Any), nl,
	future_all([], All0), future_any([], Any0),
	done(All0), write(-), done(Any0), nl.
