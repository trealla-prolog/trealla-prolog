% A cleanup run by a cut, by a thread's exit or by thread_cancel/1 ran in the module current at that moment, not in
% the one its setup_call_cleanup/3 was called in, so its assertz/1 went to the module that cut, exited or waited.

:- initialization(main).

:- dynamic(started/0).

g(X) :- setup_call_cleanup(true, member(X, [1, 2]), assertz(seen(cut))).

leftover :- setup_call_cleanup(true, member(_, [1, 2]), assertz(seen(exit))), cm:quit.

waiting :- setup_call_cleanup(true, (assertz(started), cm:wait), assertz(seen(cancel))).

% A cleanup's own calls left their module as the cutter's, so a cutter resumed by backtracking went on in it.

with_res(X) :- setup_call_cleanup(true, member(X, [a, b]), release).
release.

% thread_cancel/1 detaches the thread, so a join doesn't wait for its cleanup.

until(G, N) :-
	(	catch(G, _, fail) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	true
	).

until_seen(K, N) :- until((user:seen(K) ; cm:seen(K)), N).

where(K) :-
	(	catch(user:seen(K), _, fail) -> W = user
	;	catch(cm:seen(K), _, fail) -> W = cm
	;	W = nowhere
	),
	format("~w: ~w~n", [K, W]).

main :-
	assertz(cm:(first(G) :- call(G), !)),
	assertz(cm:(quit :- once(thread_exit(done)))),
	assertz(cm:(wait :- (sleep(5) -> true ; true))),
	assertz(cm:(num(1))), assertz(cm:(num(2))), assertz(cm:(num(3))),
	assertz(cm:(pick(N) :- num(N))),
	assertz(cm:(each(G) :- forall(pick(N), (once(G), assertz(hit(N)))))),
	cm:first(g(_)),
	where(cut),
	cm:each(with_res(_)),
	findall(N, catch(cm:hit(N), _, fail), Hs),
	format("hits in cm: ~w~n", [Hs]),
	(	current_prolog_flag(threads, true) ->
		thread_create(leftover, T1, []),
		thread_join(T1, _),
		where(exit),
		thread_create(waiting, T2, []),
		until(started, 250),
		thread_cancel(T2),
		catch(thread_join(T2, _), _, true),
		until_seen(cancel, 250),
		where(cancel)
	;	format("exit: user~ncancel: user~n")
	).
