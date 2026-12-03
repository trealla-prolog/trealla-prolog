% A term escaping its frame is copied out by structure. A list in a clause keeps its full size only in its first cell,
% so a tail of one copied cell by cell took a stray head and garbage, and len/2 below also found lengths 3, 4, ...
% (eyelet's quine-mccluskey.pl, whose minimality check answered both true and false).

:- initialization(main).
:- dynamic(cache/2).

len([], 0).
len([_|T], N) :- len(T, N1), N is N1 + 1.

get(C) :- cache(_, C).
h(S) :- get(C), len(C, S).

main :-
	sort([[x,x,'1','1'],['0','0',x,x]], L),
	assertz(cache(x, L)),
	findall(S, (h(S), (S > 3 -> ! ; true)), R),
	write(R), nl.
