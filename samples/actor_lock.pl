% A code lock on library(gen_statem): buttons are casts, the right code
% opens it, a state timeout locks it again, and buttons pressed while it
% is open are postponed until it has locked.
%
%	tpl samples/actor_lock.pl -g main,halt

:- use_module(library(actors)).
:- use_module(library(gen_statem)).
:- use_module(library(lists)).

lock(init(Code, ok(locked, d(Code, [])))).
lock(state_enter).
lock(event(enter, _, S, _, keep_state_and_data)) :-
	format("  ~w~n", [S]).
lock(event(cast, button(B), locked, d(Code, Buf0), R)) :-
	append(Buf0, [B], Buf1),
	length(Code, N),
	( length(Buf1, M), M > N -> Buf1 = [_|Buf] ; Buf = Buf1 ),	% the last N presses
	(	Buf == Code
	->	R = next_state(open, d(Code, []), [state_timeout(0.2, lock)])
	;	R = keep_state(d(Code, Buf))
	).
lock(event(cast, button(_), open, _, keep_state_and_data(postpone))).
lock(event(state_timeout, lock, open, D, next_state(locked, D))).
lock(event(call(From), state, S, _, keep_state_and_data([reply(From, S)]))).

press(P, Bs) :-
	format("press ~w~n", [Bs]),
	forall(member(B, Bs), gen_statem_cast(P, button(B))).

pause(Secs) :- \+ actor_recv('$pause', [timeout(Secs)]).

main :-
	gen_statem_start(lock, [1,2,3], P),
	press(P, [9,1,2,3]),
	pause(0.1),
	press(P, [1,2,3]),		% while open: they wait, and open it again once it locks
	pause(0.4),
	gen_statem_call(P, state, S),
	format("finally ~w~n", [S]),
	gen_statem_stop(P).
