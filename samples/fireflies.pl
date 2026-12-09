% Fireflies: a thread per performance core, a meadow of firefly actors on each, flashing into step.
%
%	tpl samples/fireflies.pl -g run,halt               watch for 30 seconds
%	tpl samples/fireflies.pl -g 'run(60),halt'
%	tpl samples/fireflies.pl -g 'run(20,plain),halt'   print how in step they are, once a second
%
% Each firefly is an actor of library(actors) with its own clock: it waits for its next flash in actor_recv/2 with a
% timeout. A neighbour's flash arriving first pushes the clock forward, a little more the nearer it was to flashing
% anyway (Mirollo and Strogatz's pulse-coupled oscillators), and from random starts the meadow drifts into flashing
% together.
%
% The meadow is cut into one band of columns per thread, each band a colour and a thread actor whose fireflies are task
% actors on its thread. A Pid is a Pid whatever the actor runs on, so a firefly at a band's edge flashes to neighbours
% on the next thread just as to its own, and the rhythm crosses threads to spread. The threads come from the
% cpu_count_performance flag, as the efficiency cores of a mixed chip would only lag; the main thread draws, on a frame
% clock of actor_send_after/4.
%
% Each band's fireflies are linked to it and the main thread monitors the bands, so at the end it ends each band with
% actor_exit/2, its fireflies die with it as linked Erlang processes do, and a down message says when it has gone.
%
% Every loop here that runs for the whole show is a tail recursion carrying its state, and the collector frees each
% round's terms as it goes.

:- use_module(library(actors)).
:- use_module(library(assoc)).
:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(library(random)).
:- use_module(library(yall)).

width(38).			% fireflies across, two characters each
height(18).
period(1.0).		% seconds between flashes when left alone
nudge(0.02).		% how far a neighbour's flash moves a firefly's state
refractory(0.2).	% the part of a period after flashing in which flashes are ignored
curve(3.0).			% how concave Mirollo and Strogatz's state curve is

threads(N) :-
	(	current_prolog_flag(cpu_count_performance, N) -> true ; N = 4 ).

run :-
	run(30).

% Draw on a terminal, which '$tty_size'/2 finds as library(tty) does; print lines otherwise.
run(Secs) :-
	(	'$tty_size'(_, _) -> run(Secs, draw) ; run(Secs, plain) ).

run(Secs, Mode) :-
	threads(NT),
	width(W),
	height(H),
	Count is W*H,
	Count1 is Count-1,
	NT1 is NT-1,
	actor_self(Main),
	numlist(0, NT1, Bs),
	maplist(spawn_band(Main, NT), Bs, Bands),
	length(Reports, NT),
	maplist([IdPs]>>actor_recv(band(IdPs)), Reports),
	append(Reports, Pairs),
	msort(Pairs, Sorted),
	pairs_values(Sorted, PList),
	Ps =.. [ps|PList],
	forall(between(0, Count1, Id), (
		findall(P, (neighbour(Id, N), N1 is N+1, arg(N1, Ps, P)), Ns),
		I is Id+1,
		arg(I, Ps, Self),
		actor_send(Self, start(Ns))
	)),
	empty_assoc(Last),
	get_time(Start),
	End is Start + Secs,
	setup_call_cleanup(begin(Mode, Count, NT), watch(Mode, Main, NT, Last, 0, Start, End), end(Mode)),
	forall(member(Band-_, Bands), actor_exit(Band, shutdown)),
	forall(member(Band-Ref, Bands), actor_recv(down(Ref, Band, _))).

spawn_band(Main, NT, B, Band-Ref) :-
	width(W),
	height(H),
	Count1 is W*H-1,
	findall(Id, (between(0, Count1, Id), band(Id, NT, B)), Ids),
	actor_spawn(meadow(Main, Ids), Band, [thread(true), monitor(Ref)]).

% Fireflies go to threads by column, so each thread's band is a strip of the meadow.
band(Id, NT, B) :-
	width(W),
	B =:= (Id mod W) * NT // W.

neighbour(Id, N) :-
	width(W),
	height(H),
	X is Id mod W,
	Y is Id // W,
	member(DX-DY, [-1-(-1), 0-(-1), 1-(-1), -1-0, 1-0, -1-1, 0-1, 1-1]),
	X1 is X+DX, X1 >= 0, X1 < W,
	Y1 is Y+DY, Y1 >= 0, Y1 < H,
	N is Y1*W + X1.

% A band: start its fireflies, tell the main thread where they are, then run them while it waits for nothing.
meadow(Main, Ids) :-
	maplist([Id, Id-P]>>actor_spawn(firefly(Main, Id), P, [link(true)]), Ids, IdPs),
	actor_send(Main, band(IdPs)),
	actor_recv(never).

% A firefly carries the time of its next flash, and flies until its band ends.
firefly(Main, Id) :-
	actor_recv(start(Ns)),
	period(P),
	random(R),
	get_time(Now),
	Next is Now + R*P,
	fly(Main, Id, Ns, Next).

% Wait for the flash; a neighbour's coming first nudges it.
fly(Main, Id, Ns, Next) :-
	get_time(Now),
	Wait is max(0.0, Next-Now),
	(	actor_recv(flash, [timeout(Wait)])
	->	get_time(T),
		nudged(Main, Id, Ns, Next, T, Next1)
	;	flash(Main, Id, Ns),
		period(P),
		get_time(T),
		Next1 is max(Next+P, T+P/2)
	),
	fly(Main, Id, Ns, Next1).

% State x = f(phase) is concave; a flash adds the nudge to x, and reaching 1 means flashing now.
nudged(Main, Id, Ns, Next, T, Next1) :-
	period(P),
	Phase is 1 - (Next-T)/P,
	refractory(Rf),
	(	Phase < Rf
	->	Next1 = Next
	;	curve(B),
		nudge(E),
		X is log(1 + (exp(B)-1)*Phase)/B + E,
		(	X >= 1
		->	flash(Main, Id, Ns),
			Next1 is T+P
		;	Phase1 is (exp(B*X)-1)/(exp(B)-1),
			Next1 is T + (1-Phase1)*P
		)
	).

flash(Main, Id, Ns) :-
	maplist([P]>>actor_send(P, flash), Ns),
	actor_send(Main, flashed(Id)).

% The main thread: every 40ms take in the flashes that came, then draw the meadow or, once a second, a line. The frame
% timer is set first, so drawing does not stretch the frame. Last maps each firefly that has flashed to when it last
% did, in ms; Shown is the last second a line was printed for.
watch(Mode, Main, NT, Last0, Shown0, Start, End) :-
	get_time(Now),
	(	Now >= End
	->	true
	;	actor_send_after(0.04, Main, frame, _),
		drain(Last0, Start, Last),
		show(Mode, NT, Last, Shown0, Shown, Start, Now),
		actor_recv(frame),
		watch(Mode, Main, NT, Last, Shown, Start, End)
	).

drain(Last0, Start, Last) :-
	(	actor_recv(flashed(Id), [timeout(0)])
	->	get_time(T),
		Ms is round((T-Start)*1000),
		put_assoc(Id, Last0, Ms, Last1),
		drain(Last1, Start, Last)
	;	Last = Last0
	).

% How in step they are: the length of the mean of each firefly's phase as a unit vector, 0 scattered to 1 together.
sync(Last, Start, Now, R) :-
	period(P),
	Ms is (Now-Start)*1000,
	assoc_to_values(Last, Ls),
	findall(C-S, (member(L, Ls), A is 2*pi*(Ms-L)/(1000*P), C is cos(A), S is sin(A)), CSs),
	length(CSs, N),
	(	N =:= 0
	->	R = 0.0
	;	foldl([C-S, C0-S0, C1-S1]>>(C1 is C0+C, S1 is S0+S), CSs, 0.0-0.0, SC-SS),
		R is sqrt(SC*SC + SS*SS)/N
	).

show(plain, _, Last, Shown0, Shown, Start, Now) :-
	Secs is floor(Now-Start),
	(	Secs > Shown0
	->	Shown = Secs,
		sync(Last, Start, Now, R),
		bar(R, Bar),
		format("~t~d~3| s  sync ~2f  ~s~n", [Secs, R, Bar])
	;	Shown = Shown0
	).
show(draw, NT, Last, Shown, Shown, Start, Now) :-
	width(W),
	height(H),
	Ms is (Now-Start)*1000,
	H1 is H-1,
	W1 is W-1,
	format("\e[H", []),
	forall(between(0, H1, Y), (
		forall(between(0, W1, X), (
			Id is Y*W + X,
			(	get_assoc(Id, Last, L) -> true ; true ),
			B is X*NT // W,
			cell(L, Ms, B)
		)),
		format("\e[0m~n", [])
	)),
	sync(Last, Start, Now, R),
	bar(R, Bar),
	Secs is round(Now-Start),
	Count is W*H,
	format("~n ~d fireflies on ~d threads   sync ~2f  ~s  ~d s\e[K~n ", [Count, NT, R, Bar, Secs]),
	forall(between(1, NT, T), (B is T-1, colour(B, 1.0, C), format("\e[38;5;~dm●\e[0m thread ~d   ", [C, T]))),
	format("\e[K", []),
	flush_output.

% Lit for a moment after a flash and fading within 0.3 seconds, otherwise a dim dot.
cell(L, Ms, B) :-
	(	integer(L), Age is Ms-L, Age < 300
	->	Glow is (1 - Age/300)**2,
		colour(B, Glow, C),
		format("\e[38;5;~dm● ", [C])
	;	format("\e[38;5;236m· ", [])
	).

% A 256-colour cube index for band B's hue at brightness Glow.
colour(B, Glow, C) :-
	Hues = [5-5-0, 1-5-1, 0-4-5, 5-2-5, 5-3-0, 2-3-5],
	length(Hues, NH),
	K is B mod NH,
	nth0(K, Hues, R-G-Bl),
	Rq is round(R*Glow),
	Gq is round(G*Glow),
	Bq is round(Bl*Glow),
	(	Rq+Gq+Bq =:= 0 -> C = 236 ; C is 16 + 36*Rq + 6*Gq + Bq ).

bar(R, Bar) :-
	N is round(R*20),
	M is 20-N,
	length(Fs, N),
	maplist(=('█'), Fs),
	length(Es, M),
	maplist(=('░'), Es),
	append(Fs, Es, Bar).

begin(draw, _, _) :- format("\e[?25l\e[2J", []).
begin(plain, Count, NT) :- format("~d fireflies on ~d threads~n", [Count, NT]).

end(draw) :- format("\e[0m\e[?25h~n", []).
end(plain).
