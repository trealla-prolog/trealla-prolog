:- module(concurrent, [
	future/3,
	future_all/2,
	future_any/2,
	future_cancel/1,
	future_done/1,
	await/2
	]).

:- dynamic('$concurrent_count'/1).
:- dynamic('$future'/1).
:- dynamic('$future_result'/2).

'$concurrent_count'(0).

% Results used to come back over send/1 into the parent's queue and be
% read with recv/1. Both went in GUSTTO phase 1, along with await/0, so
% a finished task records its result in the database instead - which it
% shares with its parent, being a subquery of it.
%
% await/0 was the one that mattered: it let the parent run tasks until
% *one* reported, which is what any/2 needs to resolve on the first
% result rather than the last. task_end_wait/0 does that job - a task calling
% it releases the parent from task_wait/0 with the rest still queued - so
% each task calls it as it finishes, either way, and the waiters below
% loop over task_wait/0 until they see what they are after.

% sig_atomic/1 keeps a task_time_slice slice from splitting a read and its write.

future(Template, Goal, F) :-
	sig_atomic((retract('$concurrent_count'(N)), N1 is N + 1, assertz('$concurrent_count'(N1)))),
	F = '$future'(N1),				% not from 0, which '$cancel_future'/1 takes any other task for
	assertz(F),
	copy_term(Template-Goal, Template1-Goal1),
	task_call(future_goal_, Template1, Goal1, F).

% The future's task. Its result is kept first, true(Template) or exception(Ball), and then it is done, by a cleanup as
% the task may end with neither: its goal failed or called halt/0. One cancelled is done already, and if it hadn't
% started it doesn't.

future_goal_(Template, Goal, F) :-
	clause(F, _),
	!,
	F = '$future'(N),
	'$set_future'(N),
	setup_call_cleanup(true, future_result_(Template, Goal, F), (ignore(retract(F)), task_end_wait)).
future_goal_(_, _, _) :-
	task_end_wait.

future_result_(Template, Goal, F) :-
	catch(
		(Goal -> future_keep_(F, true(Template)) ; true),
		E,
		('$cut_cycles'(E, E1), future_keep_(F, exception(E1)))
	).

future_keep_(F, R) :-
	( clause(F, _) -> assertz('$future_result'(F, R)) ; true ).

:- meta_predicate(future(-,0,?)).
:- help(future(+term,+callable,?list), [iso(false)]).

future_all(Fs, all(Fs)).
future_any(Fs, any(Fs)).

:- help(future_all(+list,-term), [iso(false)]).
:- help(future_any(+list,-term), [iso(false)]).

% Each waiter runs task_wait/0 until what it wants shows up, or until the
% futures it waits on are all done. One done with no result fails, and one
% whose goal threw raises its ball, as in Tau Prolog. all/1 raises the first
% of its list that threw; any/1 does only if none succeeded. Done is looked
% at before the result: a slice between the two could otherwise bring both.

await(all(Fs), Templates) :-
	!,
	findall(F-V, (member(F,Fs), await_one_(F,V)), Msgs),
	msort(Msgs, Msgs1),
	strip_prefix_(Msgs1, [], Templates).

await(any(Fs), Template) :-
	!,
	await_any_(Fs, Template).

await(F, Template) :-
	await_one_(F, Template).

await_one_(F, Template) :-
	(	future_done(F)
	->	(	retract('$future_result'(F, true(Template))) -> true
		;	retract('$future_result'(F, exception(E))) -> throw(E)
		)
	;	task_wait,
		await_one_(F, Template)
	).

await_any_(Fs, Template) :-
	( forall(member(F, Fs), future_done(F)) -> Done = true ; Done = false ),
	(	member(F, Fs), retract('$future_result'(F, true(Template)))
	->	true
	;	Done == true
	->	( member(F, Fs), retract('$future_result'(F, exception(E))) -> throw(E) )
	;	task_wait,
		await_any_(Fs, Template)
	).

future_cancel(all(Fs)) :-
	!,
	forall(member(F, Fs), future_cancel(F)).
future_cancel(any(Fs)) :-
	!,
	forall(member(F, Fs), future_cancel(F)).
future_cancel(F) :-
	F = '$future'(N),
	'$cancel_future'(N),
	ignore(retract(F)).

future_done(all(Fs)) :-
	!,
	forall(member(F, Fs), future_done(F)).
future_done(any(Fs)) :-
	!,
	member(F, Fs),
	future_done(F),
	!.
future_done(F) :-
	\+ clause(F, _).

:- help(await(+term,?term), [iso(false)]).

strip_prefix_([], L0, L) :- reverse(L0, L).
strip_prefix_([_-V|Rest], Init, L) :-
	strip_prefix_(Rest, [V|Init], L).
