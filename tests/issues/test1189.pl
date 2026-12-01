% Issue #1189: a plain variable bound by the same unification as an attributed one stays bound for the hooks, so
% an attribute a hook gives it is kept.

:- initialization(main).
:- use_module(library(dif)).
:- use_module(library(atts)).

:- attribute seen/1.

verify_attributes(_, Value, []) :-
	copy_term(Value, C),
	nb_setval(seen, C).

main :-
	check(issue, \+ (dif(A1,B1), A1=[[]], C1=[D1|E1], E1=[[]|F1], C1=[F1|B1], E1=[[]])),
	check(issue_dif_last, \+ (A2=[[]], C2=[D2|E2], E2=[[]|F2], C2=[F2|B2], E2=[[]], dif(A2,B2))),
	check(compound, \+ (dif(A3,B3), A3=[[]], C3=f(D3,E3), E3=[[]|F3], C3=f(F3,B3), F3=[])),
	check(compound_swapped, \+ (dif(A4,B4), A4=[[]], C4=f(E4,D4), E4=[[]|F4], C4=f(B4,F4), F4=[])),
	check(both_unbound, \+ (dif(A5,B5), C5=[D5|E5], E5=[[]|F5], C5=[F5|B5], F5=[], A5=[[]])),
	check(residual_kept, (dif(A6,B6), A6=[[]], C6=[D6|E6], E6=[[]|F6], C6=[F6|B6], copy_term(D6, _, G6), G6 \== [])),
	check(still_apart, (dif(A7,B7), A7=[[]], C7=[D7|E7], E7=[[]|F7], C7=[F7|B7], F7=[a])),
	check(hook_sees_plain_binding, (put_atts(X8, +seen(1)), f(X8,P8) = f(g(P8),a), nb_getval(seen, S8), S8 == g(a))).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).
