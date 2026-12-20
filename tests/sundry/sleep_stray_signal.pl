% A SIGUSR2 with no thread signal behind it, as when thread_signal/2's lands after the sleep's poll has run the signal
% it was sent for, ended sleep/1 with time_limit_exceeded (seen on OpenBSD in thread_signal_main.pl). It sleeps on.

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true),
		\+ ( current_prolog_flag(os, OS), memberchk(OS, [windows, wasi, emscripten]) )
	->	run
	;	write(slept-full), nl		% no SIGUSR2 or no subprocesses there
	).

run :-
	thread_signal(main, true),			% installs the handler a thread signal's SIGUSR2 runs
	process_create(path(sh), ['-c', 'sleep 0.2; kill -USR2 $PPID'], [process(P)]),
	'$monotonic_time'(T0),
	catch((sleep(1), R = slept), E, R = E),
	'$monotonic_time'(T1),
	process_wait(P, _),
	D is T1 - T0,
	( D >= 0.95 -> L = full ; L = short(D) ),
	write(R-L), nl.
