% open/4 ignored an eof_action, reposition or bom value it didn't know, so eof_action(foo) opened the stream with
% the default. As in Scryer and GNU, and as type/1 already did, it is domain_error(stream_option, Option).
% encoding(E) took any atom, so encoding(iso_latin_1) read the file as UTF-8. Now only the names for what is done.

:- initialization(main).

main :-
	F = 'tmp_open_option_values.txt',
	open(F, write, W), write(W, x), close(W),
	forall(member(O, [eof_action(foo), reposition(foo), bom(foo), type(foo), eof_action(error), eof_action(eof_code), eof_action(reset), reposition(true), bom(false)]),
		try(F, [O], O)),
	forall(member(E, [nosuch, '', utf8x, iso_latin_1, 'ISO-8859-1', utf16le, 'UTF-16', octet, 1, f(x), _, utf8, 'UTF-8', 'utf-8', text, ascii, 'US-ASCII']),
		try(F, [encoding(E)], encoding(E))),
	forall(member(L, [[type(binary), encoding(octet)], [encoding(octet), type(binary)], [type(binary), encoding(nosuch)], [encoding(nosuch), encoding(utf8)], [encoding(octet), type(text)]]),
		try(F, L, L)),
	delete_file(F).

try(F, L, T) :-
	catch((open(F, read, S, L), close(S), R = ok), error(E, _), R = E),
	\+ \+ (numbervars(T-R, 0, _), print(T-R), nl).
