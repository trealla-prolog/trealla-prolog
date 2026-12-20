% format/2,3 given a packed string as the argument list, or as its tail, took the cells after it for arguments:
% format("~w~n", "ab") printed the goal that came next.

:- initialization(main).

t(Name, G) :- catch((G -> R = yes ; R = no), error(E, _), R = E), writeq(Name-R), nl.

main :-
	t(whole, (format(atom(A1), "~w~w", "ab"), writeq(A1), nl)),
	t(tail, (format(atom(A2), "~w~w~w", [x|"ab"]), writeq(A2), nl)),
	t(directives, (format(atom(A3), "~a|~w|~q", "abc"), writeq(A3), nl)),
	t(column, (format(atom(A4), "~w~t~6|~w", "ab"), writeq(A4), nl)),
	t(too_many, format(atom(_), "~w", "ab")),
	t(too_many_tail, format(atom(_), "~w", [x|"ab"])),
	t(too_few, format(atom(_), "~w~w~w", "ab")),
	t(as_list, format(atom(_), "~w", [a,b])),
	codes.

:- set_prolog_flag(double_quotes, codes).

codes :-
	t(codes, (format(atom(A1), "~c~c", "ab"), writeq(A1), nl)),
	t(codes_count, (format(atom(A2), "~*c", [3|"a"]), writeq(A2), nl)).
