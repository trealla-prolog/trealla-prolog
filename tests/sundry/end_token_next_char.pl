% What may follow an end token was asked of isalnum() a byte at a time, so for a character over 0x7F it was up to the
% locale: "a.é" was read as a and then a syntax error on Linux, "a." and a no-break space as an error on macOS. Now only
% layout ends the term there, as in SWI and Scryer.

:- initialization(main).

file('tmp.end_token_next_char').

t(C) :-
	file(F), open(F, write, S), atom_codes(A, [0'a, 0'., C, 0' , 0'b, 0'., 10]), write(S, A), close(S),
	open(F, read, R), one(R, T1), one(R, T2), close(R), format("~16r ~q ~q~n", [C, T1, T2]).

one(S, T) :- catch(read(S, T), error(E, _), T = E).

main :-
	forall(member(C, [0'b, 0'%, 0xE9, 0xC9, 0x3B1, 0x5D0, 0x4E2D, 0xD7, 0x2260, 0x1F600, 0xA0, 0x3000]), t(C)),
	file(F), delete_file(F).
