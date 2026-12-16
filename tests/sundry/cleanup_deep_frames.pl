% #1210: nested call_cleanup/2 left its finished frames behind once their slots spanned two pages, and each return
% scanned them all again: quadratic. Their frames are freed now, however deep.

:- initialization(main).

deep2(0, G) :- !, G.
deep2(N, G) :- M is N-1, call_cleanup(deep2(M, G), dummy).

dummy.

deep3(0) :- !.
deep3(N) :- M is N-1, setup_call_cleanup(true, deep3(M), true).

left(Name, G) :-
	statistics(frames, F0),
	call(G),
	statistics(frames, F),
	D is F - F0,
	( D < 100 -> R = ok ; R = left(D) ),
	write(Name-R), nl.

main :-
	left(call_cleanup_1000, deep2(1000, true)),
	left(call_cleanup_100000, deep2(100000, true)),
	left(setup_call_cleanup_100000, deep3(100000)).
