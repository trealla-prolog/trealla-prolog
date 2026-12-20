% writeq/1 put spaces round an operator next to a quoted atom that starts with a non-letter, '' - ab and - '';
% the closing or opening quote already ends the token, so they go, as in SWI, Scryer and GNU.

:- initialization(main).

main :-
	forall(member(T, [''-ab, '_Z'=x, '.'-2, ''+'', f(''-''), '\n'-a, ''* -1, -(''), -('_Z'), \+('.'), - - '', f(-''),
			'+++'=a, -('+++'), 'a b'-c, - a, -(1), - (-), \+ (a,b), [] - a, '{}' - a]),
		(writeq(T), nl)),
	forall(member(T, [''-ab, -('')]), (print(T), nl)),
	forall(member(T, [''-ab, '_Z'=x]), (write(T), nl)).
