% process_create/3's stdin/stdout/stderr(std) gave the child the current stream's index as its file descriptor: with
% current output a file, echo's fd 1 was some other fd and its output was lost. As in SWI, std is this process's own.

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten, windows])
	->	writeln(hello), writeln(exit(0))		% no subprocesses, or another implementation
	;	open('tmp_process_create_std.txt', write, A),
		open('tmp_process_create_std.txt', write, B),
		set_output(B), flush_output(user_output),
		process_create(path(echo), [hello], [stdout(std), process(P)]),
		process_wait(P, S),
		set_output(user_output), close(B), close(A),
		delete_file('tmp_process_create_std.txt'),
		writeq(S), nl
	).
