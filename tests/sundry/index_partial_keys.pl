% A goal's key with a variable in it, such as f(g(_),b), lost clauses to an indexed lookup: past the variable the
% clauses are in no order the goal can be compared with, but the comparison went on to the b.

:- dynamic([p/1, l/1, t/1, s/2, c/3]).

:- initialization(main).

% 4 first parts by 4 second parts by 10, so each goal below has 40 answers but where it says.

fill(C, X, Y) :- forall((member(X, [1,2,3,4]), member(Y, [a,b,c,d]), between(1, 10, _)), assertz(C)).

n(G) :- n(G, 40).
n(G, N) :- findall(x, G, L), length(L, N0), ( N0 =:= N -> true ; print(G), format(" has ~w answers, not ~w~n", [N0, N]) ).

first :- fill(p(f(g(X),Y)), X, Y), forall(member(Y, [a,b,c,d]), n(p(f(g(_),Y)))), n(p(f(_,b))), n(p(f(g(2),_))), n(p(f(g(_),e)), 0).

list :-
	fill(l([g(X),Y]), X, Y), fill(l([[X],Y]), X, Y),
	forall(member(Y, [a,b,c,d]), (n(l([g(_),Y])), n(l([[_],Y])), n(l([[_|_],Y|_])), n(l([_,Y]), 80))),
	forall(member(X, [1,2,3,4]), (n(l([g(X)|_])), n(l([_|[X]]), 0))),
	fill(t([[k,X],Y]), X, Y), forall(member(Y, [a,b,c,d]), n(t([[k|_],Y]))).

second :- fill(s(k, f(g(X),Y)), X, Y), forall(member(Y, [a,b,c,d]), (n(s(_, f(g(_),Y))), n(s(k, f(g(_),Y))))).

% Both arguments bound, so the index on the two together once 100 lookups have wanted it. Which clauses one lost
% depended on its shape, so a few sizes.

both(As) :-
	retractall(c(_, _, _)), length(As, N), N10 is N*10, N40 is N*40,
	forall((member(X, As), member(Y, [a,b,c,d]), between(1, 10, _)), assertz(c(f(X), Y/1, x))),
	forall(between(1, 200, _), \+ c(f(1), b/1, y)),
	forall(member(Y, [a,b,c,d]), (n(c(f(_), Y/1, _), N10), n(c(f(_), Y/_, _), N10), n(c(f(3), Y/1, _), 10))),
	n(c(f(3), _/1, _)), n(c(f(_), _/1, _), N40).

% Clauses that differ past the variable are no reason for a choicepoint.

det(G) :- call_cleanup(G, D = true), ( D == true -> true ; print(G), write(' left a choicepoint'), nl ), !.

one :-
	asserta(p(f(g(1),e))), asserta(l([g(1),e])), asserta(c(f(1), e/1, x)),
	det(p(f(g(_),e))), det(p(f(_,e))), det(l([_,e])), det(c(f(_), e/1, _)),
	det(retract(p(f(_,e)))), det(retract(l([_,e]))), det(retract(c(f(_), e/1, _))).

% clause/2 and retract/1 look clauses up the same way.

changed :-
	n(clause(p(f(g(_),d)), true)), n(retract(p(f(g(_),d)))), n(p(f(g(_),d)), 0), n(p(_), 120),
	n(retract(c(f(_), d/1, _))), n(c(_, _, _), 120), retractall(l([g(_),c])), n(l(_), 280).

main :- first, list, second, forall(member(As, [[1,2,3,4,5,6], [1,2,3], [1,2,3,4]]), both(As)), one, changed, write(done), nl.
