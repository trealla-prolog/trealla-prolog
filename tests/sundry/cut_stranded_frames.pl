% A cut frees the frames of calls that left a choice it removes (docs/stranded-frames.md, option C).
% Each loop runs 20000 times: a frame an iteration would show as max_frames in the tens of thousands.

:- use_module(library(freeze)).
:- use_module(library(dif)).
:- use_module(library(lists)).

ch :- append(_, [x|_], [a,x,b,x]).
dt :- memberchk(x, [a,x,b,x]).
p2(1). p2(2).
q2(1). q2(2).
ch2 :- p2(_), q2(_).
cd :- dd.
dd :- ee.
dd :- true.
ee :- X = 1, X == 1.
chc :- call(append(_, [x|_], [a,x,b,x])).
w1 :- w2, true.
w2 :- w3, true.
w3 :- ch, true.

% One loop a row, consulted: loopI(0) stops, loopI(N) runs the row, whose h(N) or loop(N1) goes round again.

loop1(0) :- !.
loop1(N) :- ( ch -> h1(N) ; true ).
h1(N) :- N1 is N-1, loop1(N1).
loop2(0) :- !.
loop2(N) :- ( ch -> true ; true ), h2(N).
h2(N) :- N1 is N-1, loop2(N1).
loop3(0) :- !.
loop3(N) :- ( ch -> N1 is N-1, loop3(N1) ; true ).
h3(N) :- N1 is N-1, loop3(N1).
loop4(0) :- !.
loop4(N) :- ( w1 -> h4(N) ; true ).
h4(N) :- N1 is N-1, loop4(N1).
loop5(0) :- !.
loop5(N) :- once(ch), h5(N).
h5(N) :- N1 is N-1, loop5(N1).
loop6(0) :- !.
loop6(N) :- ignore(ch), h6(N).
h6(N) :- N1 is N-1, loop6(N1).
loop7(0) :- !.
loop7(N) :- ch, dt, !, h7(N).
h7(N) :- N1 is N-1, loop7(N1).
loop8(0) :- !.
loop8(N) :- ( ch, dt -> h8(N) ; true ).
h8(N) :- N1 is N-1, loop8(N1).
loop9(0) :- !.
loop9(N) :- ch2, !, h9(N).
h9(N) :- N1 is N-1, loop9(N1).
loop10(0) :- !.
loop10(N) :- cd, !, h10(N).
h10(N) :- N1 is N-1, loop10(N1).
loop11(0) :- !.
loop11(N) :- chc, !, h11(N).
h11(N) :- N1 is N-1, loop11(N1).
loop12(0) :- !.
loop12(N) :- call(ch), !, h12(N).
h12(N) :- N1 is N-1, loop12(N1).
loop13(0) :- !.
loop13(N) :- catch(ch, _, true), !, h13(N).
h13(N) :- N1 is N-1, loop13(N1).
loop14(0) :- !.
loop14(N) :- user:ch, !, h14(N).
h14(N) :- N1 is N-1, loop14(N1).
loop15(0) :- !.
loop15(N) :- ch, atom(a), !, h15(N).
h15(N) :- N1 is N-1, loop15(N1).
loop16(0) :- !.
loop16(N) :- G = (ch -> true ; true), call(G), h16(N).
h16(N) :- N1 is N-1, loop16(N1).
loop17(0) :- !.
loop17(N) :- G = once(ch), call(G), h17(N).
h17(N) :- N1 is N-1, loop17(N1).
loop18(0) :- !.
loop18(N) :- G = ch, once(G), h18(N).
h18(N) :- N1 is N-1, loop18(N1).
loop19(0) :- !.
loop19(N) :- G = (ch, !), call(G), h19(N).
h19(N) :- N1 is N-1, loop19(N1).
loop20(0) :- !.
loop20(N) :- G = ch, G, !, h20(N).
h20(N) :- N1 is N-1, loop20(N1).
loop21(0) :- !.
loop21(N) :- ( ch -> true ; true ), dt, h21(N).
h21(N) :- N1 is N-1, loop21(N1).

rows(21).

% max_frames is a high-water mark for the process: a row that strands frames lifts it past the bound for good.

row(I) :- atomic_list_concat([loop, I], L), G =.. [L, 20000], call(G).

% A heap term built after the stranding call, used after the cut and passed on by a tail call.

s1(0, Acc) :- !, length(Acc, L), ( forall(member(T, Acc), T == [a,b,c]) -> R = ok ; R = bad ), write(s1(L, R)), nl.
s1(N, Acc) :- once((ch, msort([c,b,a], S))), S = [a|_], N1 is N-1, s1(N1, [S|Acc]).

% A cleanup the cut runs reads a variable of the clause whose frame the cut then frees.

sc :-
	Y = local,
	setup_call_cleanup(true, ch,
		( Y == local -> nb_getval(cleanups, C), C1 is C+1, nb_setval(cleanups, C1) ; write(bad(Y)), nl )).
s2(0) :- !.
s2(N) :- ( sc -> true ; true ), N1 is N-1, s2(N1).

% Backtracking into an older choice after the frames above it went.

s3 :- findall(Z, ( member(X, [1,2,3]), Z = f(X, Y), ( ch -> Y = X ; true ), X >= 2 ), L), write(s3(L)), nl.

% A frozen goal and a dif/2 whose conditions leave choices, and a residue scan around one.

s4(0) :- !.
s4(N) :- freeze(V, (ch -> true ; true)), V = N, dif(A, b), ( ch -> A = a ; true ), A == a, N1 is N-1, s4(N1).
s5 :- call_residue_vars(( dif(A, b), ( ch -> true ; true ), A = a ), Vs), length(Vs, L), write(s5(L)), nl.

main :-
	rows(Count),
	forall(between(1, Count, I), (
		catch(row(I), E, (write(row(I, E)), nl)),
		statistics(max_frames, F),
		( F < 1000 -> true ; write(row(I, frames(F))), nl )
	)),
	write(rows(Count)), nl.

:- initialization((
	main,
	s1(1000, []),
	nb_setval(cleanups, 0), s2(1000), nb_getval(cleanups, C), write(s2(C)), nl,
	s3,
	( s4(1000) -> write(s4(ok)) ; write(s4(fail)) ), nl,
	s5
)).
