% A character of text that isn't UTF-8, such as a Latin-1 file's, had no length where its bytes kept starting another one,
% so length/2 of the line "été été" never ended. Others took in letters after them: "été" was one character. And the last
% of a mapped file that fills its last page was read past the end.

:- initialization(main).

put_bytes([], _).
put_bytes([B|Bs], S) :- put_byte(S, B), put_bytes(Bs, S).

file(Bs) :- open('tmp.ill_formed_text', write, S, [type(binary)]), put_bytes(Bs, S), close(S).

line(Bs, Cs, Str) :-
	file(Bs),
	open('tmp.ill_formed_text', read, R), read_line_to_codes(R, Cs), close(R),
	open('tmp.ill_formed_text', read, R2), read_line_to_string(R2, Str), close(R2).

line([0xe9,0't,0xe9]).
line([0xe9,0't,0xe9,0' ,0xe9,0't,0xe9]).
line([0xc0,0xc0,0xc0,0xc0,0xc0,0xc0,0xc0,0xc0]).
line([0xe9,0xbb,0'a,0xbb]).
line([0xff,0x80,0x80,0x80,0x80,0x80,0x80,0'a]).
line([0xfc,0xfc,0'a,0xe9]).
line([0xc3,0xa9,0't,0xc3,0xa9]).
line([0xf0,0x9f,0x98,0x80,0xf0,0x9f]).

main :-
	(	line(Bs), line(Bs, Cs, Str),
		length(Cs, N), findall(C, member(C, Cs), L), length(L, N2), length(Str, N3),
		write([N,N2,N3]), nl, fail
	;	true
	),
	csv,
	mapped,
	delete_file('tmp.ill_formed_text').

% A byte whose low bits are a NUL's or a line end's ended a CSV line, though the line went on, and its fields never did

csv :- csv([0xc0,0xca,0xcd,0xe0,0xea,0xed,0xf0,0xf8,0xfc,0xfe,0x80,0x8a,0x8d]).

csv([]).
csv([B|Bs]) :- file([0'1,0',,0'a,B,0'b,0',,0'3,10]), open('tmp.ill_formed_text', read, R), read_line_to_string(R, L), close(R),
	parse_csv_line(L, Fs), length(Fs, N), write(csv(B,N)), nl, csv(Bs).

% 64 KB fills the last page whatever the size of one

mapped :-
	open('tmp.ill_formed_text', write, S, [type(binary)]), forall(between(1, 65535, _), put_byte(S, 0'a)), put_byte(S, 0xe9), close(S),
	open('tmp.ill_formed_text', read, R, [mmap(X)]), length(X, N), close(R),
	write(mapped(N)), nl.
