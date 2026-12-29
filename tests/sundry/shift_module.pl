% The goals of a continuation go on in the modules they are of, wherever it is called from, and then its caller goes on
% in its own. They ran in the one reset/3 was called in, so a goal made at run time wasn't found, or was another's, as
% after a tnot/1 that had to wait.

:- module(shift_module, []).
:- use_module(library(tabling)).
:- initialization(main).
:- dynamic([note/1, user:note/1, shift_module_b:note/1]).

fact(1).
fact(2).

ask(X) :- shift(ask(X)).

body(X-Y) :- ask(N), G =.. [N, X], call(G), once(inner(Y)), assertz(note(X)).
inner(Y) :- ask(N), G =.. [N, Y], G.

% To be called in user, and so handled there, or called there in a longer goal, or in a third module

user_clause((handle(G) :- reset(G, Ball, Cont), handled(Ball, Cont))).
user_clause((handled(_, Cont) :- Cont == none, !)).
user_clause((handled(ask(fact), cont(C)) :- handle(C))).
user_clause((first(G, C) :- reset(G, ask(fact), cont(C)))).
user_clause((longer(G, X) :- first(G, C), call((C, N = here, call(N, X), assertz(note(X)))))).
user_clause((elsewhere(G, X) :- first(G, C), shift_module_b:run(C, X))).
user_clause((waits(X) :- shift(ask(fact)), here(X))).
user_clause(here(user)).

b_clause((run(C, X) :- call(C), N = here, call(N, X), assertz(note(X)))).
b_clause((inside(G) :- reset(G, _, cont(C)), call(C))).
b_clause(here(b)).

:- table p/1, q/1.
p(X) :- fact(X), tnot(q(X)), G =.. [fact, X], call(G), assertz(note(p(X))).
q(X) :- fact(X), X > 1, tnot(p(X)).

show(T, G) :- findall(T, G, L), writeq(L), nl.
notes(M) :- findall(X, M:retract(note(X)), L0), sort(L0, L), writeq(M:L), nl.

main :-
	forall(user_clause(C), assertz(user:C)),
	forall(b_clause(C), assertz(shift_module_b:C)),
	show(R, user:handle(shift_module:body(R))), notes(shift_module),
	show(X, user:longer(shift_module:inner(_), X)), notes(user),
	show(X, user:elsewhere(shift_module:inner(_), X)), notes(shift_module_b),
	show(X, shift_module_b:inside(user:waits(X))),
	show(X-D, call_delays(p(X), D)), notes(shift_module).
