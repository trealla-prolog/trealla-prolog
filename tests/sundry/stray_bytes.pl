% Text with bytes that go on with no character, such as a Latin-1 file's «ab», lost one from its end for each in
% atom_upper/2, atom_lower/2 and format/2's ~s. And ~5s of a string padded it to 6 columns.

:- initialization(main).

line(Bs, A) :-
	open('tmp.stray_bytes', write, S, [type(binary)]), forall(member(B, Bs), put_byte(S, B)), close(S),
	open('tmp.stray_bytes', read, R), read_line_to_string(R, L), close(R), delete_file('tmp.stray_bytes'),
	atom_chars(A, L).

t(A) :- atom_codes(A, Cs), write(Cs), nl.

main :-
	line([0xab,0'a,0'B,0xbb], A), t(A),
	atom_upper(A, U), t(U), atom_lower(A, L), t(L), format(atom(F), "~s", [A]), t(F), format(atom(F3), "~3s", [A]), t(F3),
	format("~5s|~3s|~2s|~0s|~s|~n", ["abc","abc","abc","abc","abc"]),
	format("~5s|~2s|~n", [[0'a,0'b,0'c],[0'a,0'b,0'c]]).
