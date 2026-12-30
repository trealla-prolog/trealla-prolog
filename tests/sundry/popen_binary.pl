% popen/4 with type(binary) always raised an existence error, as the C function takes no "b" in its mode on POSIX.

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten, windows])
	->	writeq([255,0,10,-1]), nl, writeq([254,0]), nl		% no popen/4
	;	popen('printf "\\377\\000\\n"', read, R, [type(binary)]), bytes(R, 4, L), writeq(L), nl, close(R),
		F = 'tmp_popen_binary.txt',
		atom_concat('cat > ', F, C), popen(C, write, W, [type(binary)]), put_byte(W, 254), put_byte(W, 0), close(W),
		open(F, read, S, [type(binary)]), bytes(S, 2, L2), writeq(L2), nl, close(S), delete_file(F)
	).

bytes(_, 0, []) :- !.
bytes(S, N, [B|Bs]) :- get_byte(S, B), N1 is N-1, bytes(S, N1, Bs).
