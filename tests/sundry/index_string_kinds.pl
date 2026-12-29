% A string of codes, one of chars and a byte string were ordered in an index by their text alone, but each as a list with
% a list. That is no fixed order, so clauses were lost, and a retracted one could stay in the index once freed.

:- dynamic(p/2).

:- initialization(main).

chars(I, Cs) :- C is 0'a+I, atom_codes(A, [C,0'z]), atom_chars(A, Cs).
codes(I, Cs) :- C is 0'a+I, atom_codes(A, [C,0'z]), atom_codes(A, Cs).

key(chars, I, X) :- chars(I, X).
key(codes, I, X) :- codes(I, X).
key(char_list, I, [C|T]) :- chars(I, [C|_]), T = [z].
key(code_list, I, [C,0'z]) :- C is 0'a+I.
key(numbers, I, [N]) :- N is 200+I.
key(other, I, f(I)).

% The bytes [195,B] are one character's as text, but as bytes two, so a byte string equals another text.

key(bytes, I, X) :- B is 0x80+I, bytes([0xc3,B], X).
key(two_chars, I, X) :- B is 0x80+I, atom_codes(A, [0xc3,B]), atom_chars(A, X).
key(one_char, I, X) :- C is 0xc0+I, atom_codes(A, [C]), atom_chars(A, X).
key(two_list, I, [H,C]) :- B is 0x80+I, char_code(C, B), char_code(H, 0xc3).

put_bytes([], _).
put_bytes([B|Bs], S) :- put_byte(S, B), put_bytes(Bs, S).

bytes(Bs, X) :-
	File = 'tmp.index_string_kinds',
	open(File, write, S, [type(binary)]), put_bytes(Bs, S), close(S),
	open(File, read, R, [type(binary),mmap(X0)]), copy_term(X0, X), close(R), delete_file(File).

% Lines of a Latin-1 file: as they aren't UTF-8, their codes run in another order than their bytes, and so do their chars
% where one of two that start alike goes on, as in the last ones, "é»" and "éç".

key(latin1, I, X) :- latin1(codes, I, X).
key(latin1_list, I, X) :- latin1(codes, I, L), append(L, [], X).
key(latin1_chars, I, X) :- latin1(chars, I, X).
key(latin1_char_list, I, X) :- latin1(chars, I, L), append(L, [], X).

% Of three such lines, all as strings of codes, one could be lost: in the first a character had no length.

french([0xe9,0't,0xe9,0' ,0xe9,0't,0xe9]).
french([0xe0]).
french([0xe9,0't,0xe9]).

key(french, I, X) :- findall(L, french(L), Ls), ( nth0(I, Ls, Bs) -> true ; C is 0'A+I, Bs = [0'x,C] ), line(codes, Bs, X).
key(french2, I, X) :- J is (I+1) mod 26, key(french, J, X).

latin1(K, I, X) :-
	(	I < 8 -> C is 0xc0+I, Bs = [0'e,C,0's]
	;	I < 12 -> C is 0'a+I, Bs = [0'e,C,0's]
	;	I < 16 -> Bs = [0xc0,0xc0,0xc0,0xc0,0xc0,0xc0,0xc0,I]
	;	I mod 2 =:= 0 -> C is 0xa0+I, Bs = [0xe9,C]
	;	C is 0xe0+I-16, Bs = [0xe9,C]
	),
	line(K, Bs, X).

line(K, Bs, X) :-
	File = 'tmp.index_string_kinds',
	open(File, write, S, [type(binary)]), put_bytes(Bs, S), close(S),
	open(File, read, R), ( K == codes -> read_line_to_codes(R, X) ; read_line_to_string(R, X) ), close(R), delete_file(File).

% Each key of these kinds must find the clauses whose key unifies with it, before and after some are retracted.

kinds(Ks) :-
	retractall(p(_, _)),
	findall(X-(K/I), (member(K, Ks), between(0, 25, I), key(K, I, X)), Fs), forall(member(X-V, Fs), assertz(p(X, V))),
	found(Ks, Fs), Ks = [K1|_], retractall(p(_, K1/_)), findall(X-(K/I), (member(X-(K/I), Fs), K \== K1), Gs), found(Ks, Gs).

found(Ks, Fs) :-
	(	member(K, Ks), between(0, 25, I), key(K, I, X),
		findall(V, p(X, V), L1), findall(V, member(X-V, Fs), L2), L1 \== L2,
		write(Ks), write(' '), write(K/I), write(' has '), write(L1), write(', not '), write(L2), nl, fail
	;	true
	).

main :-
	forall(member(Ks, [
		[chars,codes,numbers], [chars,char_list,codes,code_list], [codes,char_list,other], [code_list,chars,codes,other],
		[bytes,two_chars], [two_list,bytes,one_char], [two_chars,two_list,one_char,bytes], [one_char,bytes,codes,chars],
		[latin1,latin1_list], [latin1_list,latin1,codes], [numbers,latin1,latin1_list,code_list],
		[french,french2], [french2,latin1,french],
		[latin1_char_list,latin1_chars], [latin1_chars,latin1_char_list,other], [latin1_chars,latin1,latin1_char_list,latin1_list]
	]), kinds(Ks)),
	write(done), nl.
