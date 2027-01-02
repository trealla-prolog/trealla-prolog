% A shift/1 inside a condition, \+, forall/2, once/1 or a call/1 with a !: the continuation goes on with the rest of it, and
% when the condition succeeds that cuts the else and the choices left, as if the goal had not been interrupted. The else ran
% as well, \+ \+ failed, and forall/2 went on with one answer. Each goal is run as a term and as a clause's body, and
% must print what it does with the shifts answered in place. SWI-Prolog's differ in once/1 and ignore/1, which give every
% answer left, and where the handler has a construct open. A ! inside user:(...) didn't cut what was left before the shift.

:- use_module(library(lists)).
:- initialization(main).

q(1). q(2). q(3).
w(X) :- ( var(X) -> write('_') ; write(X) ), write(' ').

shifted(G, G) :- var(G), !.
shifted(shift(B), ans(B)) :- !.
shifted(G, G1) :- G =.. [F|As], maplist(shifted, As, Bs), G1 =.. [F|Bs].

ans(ch(X)) :- !, member(X, [1,2,3]).
ans(B) :- w(B).

run(G) :- reset(G, B, C), ( C == none -> true ; C = cont(K), ans(B), run(K) ).

% The handler's own constructs must go on working: the - here, the findall/3 and the catch/3

open(G) :- reset(G, B, C), ( C == none -> true ; C = cont(K), ans(B), ( open(K) -> true ; w(-), fail ) ).
all(G) :- reset(G, B, C), ( C == none -> true ; C = cont(K), ans(B), findall(x, all(K), L), w(L) ).
caught(G) :- reset(G, B, C), ( C == none -> true ; C = cont(K), ans(B), catch(caught(K), z, w(caught)) ).

g(ite_det, ( shift(a) -> w(then) ; w(else) )).
g(ite_fail, ( shift(a), fail -> w(then) ; w(else) )).
g(ite_left, ( q(X), shift(X), X >= 2 -> w(X) ; w(else) )).
g(ite_after, ( shift(a), q(X) -> w(X) ; w(else) )).
g(ite_nested, ( ( shift(a), fail -> true ; shift(b) ) -> w(then) ; w(else) )).
g(ite_outer, (q(Y), ( shift(a), q(X) -> true ; X = 9 ), w(Y-X))).
g(two, ( q(X), shift(a), q(Y), shift(Y), Y >= 2 -> w(X-Y) ; w(else) )).
g(three, ( shift(a), q(X), shift(b), q(Y), shift(c), Y > X -> w(X-Y) ; w(else) )).
g(soft, ( q(X), shift(X), X >= 2 *-> w(X) ; w(else) )).
g(soft_fail, ( shift(a), fail *-> w(then) ; w(else) )).
g(soft_again, ( ( q(X) ; true ), ( shift(a) ; var(X) -> true ; true ) *-> w(X) ; w(else) )).
g(not, \+ shift(a)).
g(not_not, \+ \+ (shift(a), q(X), w(X))).
g(forall, forall((shift(a), q(X)), w(X))).
g(forall_action, forall(q(X), (shift(X), q(Y), shift(Y), Y >= X))).
g(forall_fails, (forall(q(X), (shift(X), X < 2)), w(wrong))).
g(once, (once((q(X), shift(X), X >= 2)), w(X))).
g(ignore, (ignore((shift(a), q(X))), w(X))).
g(call_cut, (call((q(X), shift(X), !, q(Y))), w(X-Y))).
g(call_cut_twice, (call((q(X), shift(a), q(Y), shift(b), !)), w(X-Y))).
g(call_cut_branch, (call((q(X), shift(a), ( X >= 2 -> ! ; true ))), w(X))).
g(catch_cut, (catch((q(X), shift(a), ( X >= 2 -> shift(b), ! ; true )), _, true), w(X))).
g(module_cut, (call((q(X), shift(X), user:!)), w(X))).
g(module_cut_fail, call(( q(X), shift(X), w(X), user:(!, fail) ; w(else) ))).
g(module_cut_branch, (call((q(X), shift(a), lists:user:( X >= 2 -> shift(b), ! ; true ))), w(X))).
g(module_condition, ( q(X), shift(X), user:(X >= 2, !) -> w(X) ; w(else) )).
g(choose, ( shift(ch(X)), X > 1 -> w(X) ; w(else) )).
g(choose_none, ( shift(ch(X)), X > 3 -> w(X) ; w(else) )).
g(choose_soft, ( shift(ch(X)), X > 1 *-> w(X) ; w(else) )).
g(choose_two, ( shift(ch(X)), shift(ch(Y)), X + Y > 4 -> w(X-Y) ; w(else) )).
g(choose_forall, forall(shift(ch(X)), w(X))).
g(choose_then, ( shift(ch(X)), X > 1 -> shift(ch(Y)), w(X-Y) ; w(else) )).
g(choose_fail, ( shift(ch(X)), X > 1 -> w(X), fail ; w(else) )).
g(again, catch((q(X), ( X >= 2 -> ! ; true ), once(shift(X))), _, w(ball))).

trace(G) :- ( G, w(yes), fail ; nl ).

main :- g(N, G), shifted(G, D), write(N), write(': '), trace(D), member(H, [run, body]), write(H), write(': '), R =.. [H, G], trace(R), fail.
main :- member(H-N, [open-choose, open-choose_fail, open-not, all-choose, all-two, caught-choose]), g(N, G), R =.. [H, G], write(H-N), write(': '), trace(R), fail.
main :- write(throw), write(': '), trace(caught(( shift(ch(X)), X > 1 -> throw(z) ; w(else) ))).

body(G) :- abolish(body/0), assertz((body :- G)), run(body).
