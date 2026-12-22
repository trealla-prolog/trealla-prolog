% writeq/1 with '$VAR' of more than one argument, which printed B for '$VAR'(1,b), and with user-defined operators in
% places where its output read back as another term or not at all: an xfy term left of a yfx operator of the same
% priority, a symbolic postfix operator next to other symbol characters, and a postfix operator of priority 1000 or
% more as a list's tail. Found by tests/slow/writeq_fuzz.pl.

:- initialization(main).

:- op(400, xfy, @@).
:- op(200, xf, &).
:- op(700, xfx, ===>).
:- op(1100, xf, isx).

t(T) :-
	format(chars(Cs), "~q", [T]),
	(catch(read_term_from_chars(Cs, T2, []), _, fail) -> true ; T2 = none),
	(T2 == T -> R = ok ; R = 'reads back as another term'),
	format("~s  ~w~n", [Cs, R]).

main :-
	forall(member(T, ['$VAR'(1,b), '$VAR'(27,x,y), f('$VAR'(0,[])), '$VAR'(-1), '$VAR'(x)]), t(T)),
	writeq('$VAR'(1)), nl,
	forall(member(T, [(a@@b)/c, a@@(b/c), (a@@b@@c)*d, a/(b@@c), (a@@b)@@c, (a@@b)+c, -(a@@b)/c]), t(T)),
	forall(member(T, [&($), &(+), &(&), &(1) ===> 2, &(1) = 2, (&(1), 2), [&(1)|x], f(&(1)), (&(1) :- a), &(1)-(-1)]), t(T)),
	forall(member(T, [[a|isx(b)], [a|isx(1+2)], [a|(b:-c)], [a|(:- b)], [a|dynamic(b)], [a|dynamic(b,c)], [isx(b)|c]]), t(T)).
