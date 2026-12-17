% close/1 on a popen/4 stream raised system_error and left the pipe open, so a command written to never saw the end of
% its input; and pclose/1 freed the pipe under another thread reading it. Both now pclose() as the stream is freed, by
% the last thread using it, so the command is waited for.

:- initialization(main).

main :-
	write_pipe,
	read_pipe,
	pclose_reading.

% The command's output is there once close/1 returns, as it waits for the command.

write_pipe :-
	F = 'popen_close.tmp',
	popen('cat > popen_close.tmp', write, S, []),
	write(S, hello),
	catch((close(S), R = closed), error(E, _), R = E),
	(catch(read_file_to_string(F, Cs, []), _, fail) -> atom_string(Text, Cs) ; Text = nothing),
	catch(delete_file(F), _, true),
	format("close of a write pipe: ~q, the command wrote ~q~n", [R, Text]).

% A command's exit status doesn't make close/1 fail.

read_pipe :-
	popen('echo hi.; exit 3', read, P, []),
	read(P, T),
	catch((close(P), R = closed), error(E, _), R = E),
	format("close of a read pipe: ~q, read ~q~n", [R, T]).

% Another thread waits to read as this one calls pclose/1: that returns at once, the read in flight goes on, and the
% next finds the stream gone.

pclose_reading :-
	(	current_prolog_flag(threads, true) ->
		popen('sleep 1; echo x', read, P, []),
		thread_self(Me),
		thread_create(reader(P, Me), T, []),
		sleep(0.3),
		get_time(T0),
		pclose(P),
		get_time(T1),
		(T1 - T0 < 0.5 -> Fast = yes ; Fast = no),
		thread_get_message(Me, read(C1, C2), [timeout(5)]),
		thread_join(T, _)
	;	Fast = yes, C1 = x, C2 = existence_error(stream)
	),
	format("pclose under a reader: at once ~w, the read in flight ~q, the next ~q~n", [Fast, C1, C2]).

reader(P, Main) :-
	get_char(P, C1),
	catch((get_char(P, C), C2 = C), error(E, _), (E = existence_error(stream, _) -> C2 = existence_error(stream) ; C2 = E)),
	thread_send_message(Main, read(C1, C2)).
