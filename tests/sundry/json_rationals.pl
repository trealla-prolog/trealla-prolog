% json_chars//1 wrote a rational as 1r3, which isn't JSON; now it's the float nearest it, as in SWI

:- use_module(library(json)).

:- initialization(main).

t(V) :- catch((phrase(json_chars(V), Cs), format("~s", [Cs])), error(E, _), writeq(E)), nl.

main :-
	A is 1 rdiv 3, B is -7 rdiv 2, C is 4 rdiv 2, D is 10^400 rdiv 3, E is 1 rdiv 10^400,
	t(number(A)), t(number(B)), t(number(C)), t(number(D)), t(number(E)),
	t(list([number(A), number(1), number(1.5), number(-2)])), t(pairs([string("a")-number(B)])),
	(	phrase(json_chars(number(A)), Cs), phrase(json_chars(number(F)), Cs), F =:= float(A) -> writeq(read_back) ; true ), nl,
	(	phrase(json_canonical(number(A)), Ds) -> format("~s~n", [Ds]) ; true ).
