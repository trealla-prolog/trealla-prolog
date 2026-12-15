% A goal run by call/1, call/N, M:G or a variable, last in a clause or a then-branch, reuses the frame as a goal
% written there does: each loop below runs 20000 times, and a frame an iteration would show as max_frames.

:- use_module(library(lists)).

dt :- memberchk(x, [a,x,b,x]).
ch :- append(_, [x|_], [a,x,b,x]).
qn(1). qn(2). qn(3).
r2(Y, X) :- X is Y * 10.
r2(Y, X) :- X is Y * 100.
thr(X) :- throw(oops(X)).
upred(user_upred).
m:mp(X) :- m:mq(X).
m:mq(1). m:mq(2).
m:mcall(G) :- call(G).
m:upred(m_upred).

h(N, R) :- N1 is N-1, R = c(N1).

c1(0) :- !.
c1(N) :- G = (dt -> N1 is N-1, c1(N1) ; true), call(G).
c2(0) :- !.
c2(N) :- N1 is N-1, G = c2(N1), call(G).
c3(0) :- !.
c3(N) :- N1 is N-1, G = c3(N1), G.
c4(0) :- !.
c4(N) :- call((dt -> N1 is N-1, c4(N1) ; true)).
c5(0) :- !.
c5(N) :- ( dt -> N1 is N-1, call(c5(N1)) ; true ).
c6(0) :- !.
c6(N) :- ( dt -> N1 is N-1, G = c6(N1), G ; true ).
c7(0) :- !.
c7(N) :- N1 is N-1, user:c7(N1).
c8(0) :- !.
c8(N) :- G = (ch -> N1 is N-1, c8(N1) ; true), call(G).
c9(0) :- !.
c9(N) :- ( dt -> N1 is N-1, call(c9, N1) ; true ).
c10(0) :- !.
c10(N) :- N1 is N-1, call(call(call(c10(N1)))).

:- dynamic(a1/1). :- dynamic(a2/1). :- dynamic(a3/1). :- dynamic(a4/1). :- dynamic(a5/1). :- dynamic(a6/1).

load :-
	assertz((a1(0) :- !)), assertz((a1(N) :- G = (dt -> N1 is N-1, a1(N1) ; true), call(G))),
	assertz((a2(0) :- !)), assertz((a2(N) :- call((dt -> N1 is N-1, a2(N1) ; true)))),
	assertz((a3(0) :- !)), assertz((a3(N) :- ( dt -> N1 is N-1, call(a3(N1)) ; true ))),
	assertz((a4(0) :- !)), assertz((a4(N) :- ( dt -> N1 is N-1, G = a4(N1), G ; true ))),
	assertz((a5(0) :- !)), assertz((a5(N) :- N1 is N-1, user:a5(N1))),
	assertz((a6(0) :- !)), assertz((a6(N) :- ( dt -> N1 is N-1, call(a6, N1) ; true ))).

cl(N, Acc, R) :- ( N > 0 -> N1 is N-1, G = cl(N1, [N|Acc], R), call(G) ; R = Acc ).
cn(N, Acc, R) :- ( N > 0 -> N1 is N-1, call(cn, N1, [N|Acc], R) ; R = Acc ).
cm(N, Acc, R) :- ( N > 0 -> N1 is N-1, user:cm(N1, [N|Acc], R) ; R = Acc ).

% Answers through the same calls: alternatives, a callee's cut, *->, modules, a cleanup and an error

p1(X) :- G = qn(X), call(G).
p1(9).
p2(X) :- call((member(X, [1,2,3]), !)).
p2(8).
p3(Y) :- call((member(X, [1,2]) *-> r2(X, Y) ; Y = none)).
p4(X) :- call(qn(X)).
p4(z).
p5(X) :- m:mp(X).
p6(X) :- m:mcall(upred(X)).
p7(X) :- setup_call_cleanup(true, call(qn(X)), (write(cleanup), nl)).
p8(X) :- G = thr(X), call(G).
p9(X) :- call(call(call(qn(X)))).
p10(X) :- G = user:qn(X), G.
p11(X) :- call(qn, X).

flat(Name, Goal) :-
	( catch(Goal, E, (write(Name-E), nl, fail)) -> true ; write(Name-failed), nl ),
	statistics(max_frames, F),
	( F < 1000 -> true ; write(Name-frames(F)), nl ).

t(G) :- catch((findall(G, G, L), writeq(L)), E, (E = oops(_) -> write(caught) ; write(E))), nl.

main :-
	load,
	flat(c1, c1(20000)), flat(c2, c2(20000)), flat(c3, c3(20000)), flat(c4, c4(20000)), flat(c5, c5(20000)),
	flat(c6, c6(20000)), flat(c7, c7(20000)), flat(c8, c8(20000)), flat(c9, c9(20000)), flat(c10, c10(20000)),
	flat(a1, a1(20000)), flat(a2, a2(20000)), flat(a3, a3(20000)), flat(a4, a4(20000)), flat(a5, a5(20000)),
	flat(a6, a6(20000)),
	numlist(1, 20000, L),
	flat(cl, (cl(20000, [], R1), R1 == L)), flat(cn, (cn(20000, [], R2), R2 == L)),
	flat(cm, (cm(20000, [], R3), R3 == L)),
	write(loops_done), nl,
	t(p1(_)), t(p2(_)), t(p3(_)), t(p4(_)), t(p5(_)), t(p6(_)), t(p7(_)), t(p8(_)), t(p9(_)), t(p10(_)),
	t(p11(_)).

:- initialization(main).
