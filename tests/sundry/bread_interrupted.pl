% '$bread'/3 with a count kept its buffer when a signal cut its read short, sized for that count, so a longer read
% after it wrote past the end and crashed. The buffer is dropped, as for the other counts, and a kept one grows.

:- initialization(main).
:- use_module(library(process)).

main :-
	(	current_prolog_flag(threads, true),
		\+ ( current_prolog_flag(os, OS), memberchk(OS, [windows, wasi, emscripten]) )
	->	run
	;	write(interrupted), nl, write(4000000), nl		% no SIGUSR2 or no subprocesses there
	).

run :-
	thread_signal(main, true),			% installs the handler a thread signal's SIGUSR2 runs
	process_create(path(sh), ['-c', 'printf abc; sleep 0.2; kill -USR2 $PPID; sleep 0.1; dd if=/dev/zero bs=4000 count=1000 2>/dev/null | tr "\\0" x'],
		[stdout(pipe(S)), process(P)]),
	catch(('$bread'(S, 10, _), R = read), error(E, _), (functor(E, F, _), (F == time_limit_exceeded -> R = interrupted ; R = E))),
	write(R), nl,
	'$bread'(S, 4000000, Y), string_length(Y, L), write(L), nl,
	close(S), process_wait(P, _).
