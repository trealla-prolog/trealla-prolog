% A !/0 in call/1, catch/3, reset/3 or a condition cuts as far as the goal there began, also when it is come to by going
% back into a rule the goal called, once the construct had been left: it cut the caller's choices too, and lost answers.

:- use_module(library(lists)).
:- initialization(main).

q(1). q(2).
n(1). n(2). n(3).
r(X) :- n(X), true.
s(X) :- \+ \+ n(X), n(X), true.

last(G) :- q(Z), write(z(Z)), write(' '), G.
then(G) :- q(Z), write(z(Z)), write(' '), G, true.

w(T) :- write(T), write(' ').

t(call) :- q(Z), call((r(Y), ( Y >= 2 -> ! ; true ))), w(Z-Y).
t(call_fact) :- q(Z), call((n(Y), ( Y >= 2 -> ! ; true ))), w(Z-Y).
t(two) :- q(Z), call((q(X), r(Y), ( Y >= 2 -> ! ; true ))), w(Z-X-Y).
t(disjunction) :- q(Z), call((q(X), s(Y), ( Y =:= 2, ! ; true ))), w(Z-X-Y).
t(after_not) :- q(Z), call((r(Y), ( Y >= 2 -> \+ fail, ! ; true ))), w(Z-Y).
t(nested) :- q(Z), call((q(X), call((r(Y), ( Y >= 2 -> ! ; true ))), ( X >= 2 -> ! ; true ))), w(Z-X-Y).
t(catch) :- q(Z), catch((q(X), r(Y), ( Y >= 2 -> ! ; true )), _, true), w(Z-X-Y).
t(reset) :- q(Z), reset((r(Y), ( Y >= 2 -> ! ; true )), _, _), w(Z-Y).
t(soft_cut) :- q(Z), ( r(Y), ( Y >= 2 -> ! ; true ) *-> w(Z-Y) ; w(else) ).
t(last) :- last((r(Y), ( Y >= 2 -> ! ; true ))), w(Y).
t(then) :- then((r(Y), ( Y >= 2 -> ! ; true ))), w(Y).
t(called_twice) :- last((r(X), call(r(_)), ( X >= 2 -> ! ; true ))), w(X).
t(clause) :- c(Z, Y), w(Z-Y).

c(Z, Y) :- q(Z), call((r(Y), ( Y >= 2 -> ! ; true ))), ( Z-Y == 2-1 -> ! ; true ).
c(9, 9).

% Nor does leaving one, and cutting what it left, hold on to anything

loop(0) :- !.
loop(N) :- call((r(X), X > 0)), !, N1 is N-1, loop(N1).

goal(T) :-
	member(T, [call, call_fact, two, disjunction, after_not, nested, catch, reset, soft_cut, last, then, called_twice, clause]).

main :- goal(T), write(T), write(': '), ( t(T), fail ; nl ), fail.
main :- loop(1000), write(done), nl.
