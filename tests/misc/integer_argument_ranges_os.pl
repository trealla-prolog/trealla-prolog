% As tests/sundry/integer_argument_ranges.pl, for the OS: a process id was cut to an int, so 4294967295 was -1, which
% kill() takes for every process there is. Signal 0 sends nothing.

:- initialization(main).

show(G, T) :- catch((G -> R = T ; R = no), error(E, _), R = E), writeq(R), nl.

huge(1180591620717411303429).
huge(-1180591620717411303429).
huge(4294967295).
huge(-1).
huge(0).

each(N, G, T) :- forall(huge(N), show(G, T)).

main :-
	writeln(kill), each(N1, process_kill(N1, 0), killed),
	show(process_kill(2000000000, 1180591620717411303429), killed),
	writeln(wait), each(N2, process_wait(N2, S2, [timeout(0)]), S2),
	process_create(path(sleep), ['5'], [process(P)]),
	show(process_kill(P, 0), killed), show(process_kill(P), killed), show(process_wait(P, S3), S3),
	writeln(env), process_create(path(sh), ['-c', 'echo $BIG'], [environment(['BIG'=4294967301]), stdout(pipe(Out))]),
	read_line_to_codes(Out, Cs), close(Out), show(atom_codes(Big, Cs), Big),
	writeln(chmod),
	open('integer_argument_ranges_os.tmp', write, S), close(S),
	each(N4, (posix_chmod('integer_argument_ranges_os.tmp', N4), posix_file_mode('integer_argument_ranges_os.tmp', M4)), M4),
	show((posix_chmod('integer_argument_ranges_os.tmp', 0o100640), posix_file_mode('integer_argument_ranges_os.tmp', M5)), M5),
	delete_file('integer_argument_ranges_os.tmp'),
	writeln(port),
	forall(member(N6, [1180591620717411303429, 4294967296, 65536, -1]), (
		show('$server'('http://localhost', _, [port(N6)]), opened),
		show('$client'('http://localhost', _, _, _, [port(N6)]), opened),
		show((udp_open(U), '$udp_send'(U, "x", localhost, N6, [])), sent))).

udp_open(U) :- '$server'('localhost:0', U, [udp(true)]).
