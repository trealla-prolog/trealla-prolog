% A | right after a string is held back while the reader looks for ||, and a ( after it made the string a functor:
% "ab"|(b) and ["ab"|(b)] were syntax errors, where any other term before the | was not. So was "-"||1, the string
% being taken for a minus sign, and "ab"||[](c), the [] for the end of the list.

:- initialization(main).

s(["ab"|(b)]).
s(["ab" | (b,c)]).
s([a,"ab"|(X)-X]).
s(["ab" /* | */ | /* ( */ (b)]).
s(["ab"
	|(b)]).
s([""|(b)]).
s([`ab`|(b)]).
s([f("ab")|((b))]).
s(("ab"|(b)|(c))).
s(f("ab"|(b),c)).
s({"ab"|(b)}).
s((a-->"ab"|(b),c)).
s("ab"||(b)).
s(["ab"||(b)|(c)]).
s("-"||1).
s(["-"|1]).
s([`-`|2.5]).
s("ab"||[](c)).
s("ab"||[]).
s(["-"||1,"-"|-1]).
s([-|1]).

r(S) :-
	atom_to_chars(S, Cs),
	catch((read_term_from_chars(Cs, T, []), writeq(T)), error(E, _), print(E)), nl.

atom_to_chars(S, Cs) :- atom_chars(S, Cs0), append(Cs0, " .", Cs).

main :-
	forall(s(T), (writeq(T), nl)),
	forall(member(S, ['["ab"|(b)]', '"ab"|(b)', '"ab"|(b):-(c)', '["-"|(b)]', '- "ab"|(b)']), r(S)),
	% still not functional notation
	forall(member(S, ['"ab"(b)', '"" (b)', '["ab"(b)]', '["ab"|(b)|(c)]', '["ab"|(b),c]', '["ab"|()]']), r(S)).
