% read_file_to_string/3 copied the file name before reading its options, and an option's error lost the copy: 100
% calls leaked 100 names (seen with macOS leaks). The errors are unchanged, the name's own still first.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	F = 'tmp_read_file_to_string_options.txt',
	open(F, write, W), write(W, hello), close(W),
	t(read_file_to_string(F, _, [bad])),
	t(read_file_to_string(F, _, [type(x)])),
	t(read_file_to_string(F, _, [_])),
	t(read_file_to_string([1, 2], _, [bad])),
	t((read_file_to_string(F, S1, []), S1 == "hello")),
	atom_chars(F, Cs),
	t((read_file_to_string(Cs, S2, [type(text)]), S2 == "hello")),
	forall(between(1, 100, _), catch(read_file_to_string(F, _, [bad]), _, true)),
	delete_file(F).
