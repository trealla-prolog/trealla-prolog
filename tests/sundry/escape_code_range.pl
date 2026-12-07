% An octal or hex escape past 0x10FFFF is a syntax error, however long: a value that wrapped past 2^32 read as 'A'.

:- initialization(main).

main :-
	reads(hex_max, "'\\x10FFFF\\'"),
	refuses(hex_over, "'\\x110000\\'"),
	refuses(hex_wrap, "'\\x100000041\\'"),
	reads(hex_zeros, "'\\x0000000000041\\'"),
	refuses(oct_over, "'\\4200000\\'"),
	refuses(oct_wrap, "'\\40000000101\\'"),
	refuses(oct_huge, "'\\777777777777777777777\\'"),
	reads(oct_zeros, "'\\00000000000000101\\'"),
	refuses(big_u_over, "'\\UFFFFFFFF'"),
	refuses(string_wrap, "\"\\40000000101\\\""),
	reads(code_max, "0'\\x10FFFF\\"),
	reads(code_oct_max, "0'\\4177777\\"),
	refuses(code_oct_over, "0'\\4200000\\"),
	refuses(code_oct_wrap, "0'\\40000000101\\"),
	refuses(code_hex_wrap, "0'\\x100000041\\").

reads(Name, Text) :-
	atom_chars(A, Text),
	catch((term_to_atom(T, A), codes(T, C), format("~w read ~q~n", [Name, C])), E, format("~w threw ~q~n", [Name, E])).

codes(T, C) :- atom(T), !, atom_codes(T, C).
codes(T, T).

refuses(Name, Text) :-
	atom_chars(A, Text),
	catch((term_to_atom(T, A), format("~w read ~q~n", [Name, T])), error(syntax_error(_), _), format("~w refused~n", [Name])).
