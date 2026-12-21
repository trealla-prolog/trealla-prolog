% json_chars//1 read arrays and objects nested to any depth, about 2.5 KB of memory a level, so 1 MB of [ took 1 GB.
% Past 1000 levels it now raises. A level is an array or an object, siblings don't add up, and writing has no limit.

:- use_module(library(json)).
:- use_module(library(lists)).
:- initialization(main).

rep(0, _, T, T) :- !.
rep(N, Cs, L, T) :- N1 is N - 1, append(Cs, L1, L), rep(N1, Cs, L1, T).

nested(N, Open, In, Close, S) :- rep(N, Open, L, M), append(In, M1, M), rep(N, Close, M1, []), format(string(S), "~s", [L]).

try(Label, S) :-
	(	catch(once(phrase(json_chars(_), S)), error(E, _), true) -> (var(E) -> R = read ; R = E)
	;	R = no
	),
	writeq(Label-R), nl.

deep(0, list([])) :- !.
deep(N, list([J])) :- N1 is N - 1, deep(N1, J).

main :-
	forall(member(N, [1000, 1001]),
		(	nested(N, "[", "", "]", S1), try(empty_arrays(N), S1),
			nested(N, "[", "1", "]", S2), try(arrays(N), S2),
			N1 is N - 1, nested(N1, "{\"a\":", "{}", "}", S3), try(empty_object(N), S3),
			nested(N, "{\"a\":", "1", "}", S4), try(objects(N), S4)
		)),
	nested(500, "[{\"a\":", "1", "}]", S5), try(both(1000), S5),
	nested(501, "[{\"a\":", "1", "}]", S6), try(both(1002), S6),
	nested(100000, "[", "", "", S7), try(unclosed(100000), S7),
	nested(900, "[", "1", "]", S8), format(string(S9), "[~s,~s,{\"a\":~s}]", [S8, S8, S8]), try(siblings, S9),
	nested(1001, "[", "", "]", S10), format(string(S11), "[\"~s\"]", [S10]), try(brackets_in_a_string, S11),
	deep(5000, J), once(phrase(json_chars(J), Cs)), length(Cs, Len), writeq(written(Len)), nl.
