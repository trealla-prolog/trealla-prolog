% A dynamic predicate imported under another name: retract/1 and clause/2 gave the goal the predicate's own name, so a
% term bar(X) the caller kept became foo(1). With the name it was given, it must still find every clause, each time it
% runs and whatever its arguments are.

:- initialization(main).
:- dynamic(try/2).
:- dynamic(every/2).

try(retract, X) :- retract(bar(X)).
try(retract_rule, X) :- retract((bar(X) :- true)).
try(retract_any, X-B) :- retract((bar(X) :- B)).
try(clause, X) :- clause(bar(X), true).
try(clause_ref, X) :- clause(bar(X), true, _).
try(called, X) :- bar(X).
try(kept_retract, G) :- G = bar(_), retract(G).
try(kept_clause, G) :- G = bar(_), clause(G, true).
try(rule, X) :- clause(rule(A), (foo(B), true)), ( A == B -> X = yes ; X = no ).
try(late, X) :- retract(bar(99)), X = found.
try(left, X) :- findall(Y, bar(Y), L), length(L, X).

every(clause, L) :- findall(X, clause(point(p(1,X)), true), L).
every(retract, L) :- findall(X, retract(point(p(1,X))), L).
every(left, L) :- findall(X-Y, point(p(X,Y)), L).
every(clause_4, L) :- findall(X, clause(wide(X,_,_,k), true), L).
every(retract_4, L) :- findall(X, retract((wide(X,_,_,k) :- true)), L).
every(left_4, L) :- findall(X, wide(X,_,_,_), L).

make(File) :-
	open(File, write, S),
	write(S, ':- module(tmp_renamed, [foo/1,own_rule/1,pt/1,w/4]).\n:- dynamic(foo/1).\n:- dynamic(pt/1).\n:- dynamic(w/4).\n:- dynamic(own_rule/1).\n'),
	forall(between(1, 100, I), format(S, "foo(~d).~n", [I])),
	write(S, 'own_rule(X) :- foo(X), true.\n'),
	write(S, 'pt(p(1,a)). pt(p(2,b)). pt(p(1,c)). pt(p(1,d)).\n'),
	write(S, 'w(1,2,3,k). w(4,5,6,k). w(7,8,9,z). w(1,1,1,k).\n'), close(S).

main :-
	File = 'tmp_renamed_import.pl', make(File),
	use_module(File, [foo/1 as bar,own_rule/1 as rule,pt/1 as point,w/4 as wide]), delete_file(File),
	forall(
		clause(try(What, _), _),
		(	findall(R, ( member(_, [1,2,3]), ( catch(once(try(What, X)), E, X = E) -> R = X ; R = none ) ), L),
			format("~w: ~q~n", [What, L])
		)
	),
	forall(clause(every(What, _), _), ( every(What, L), format("~w: ~q~n", [What, L]) )),
	listing(try/2).
