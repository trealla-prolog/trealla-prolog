% A goal that verify_attributes/3 gave is run in its module, but for a conjunction, which was run in user.

:- initialization(main).
:- use_module(library(atts)).
:- dynamic(met/1).

main :-
	load_text(":- use_module(library(atts)).\n:- attribute note/1.\n:- dynamic(met/1).\nput(X) :- put_atts(X, note(1)).\nverify_attributes(_, V, [assertz(met(1,V)), (true, assertz(met(2,V))), (assertz(met(3,V)) ; true)]).\n", [module(hooked)]),
	hooked:put(X), X = a,
	forall(( member(M, [hooked,user]), member(N, [1,2,3]) ), ( catch(M:met(N, V), _, V = none) -> writeq(M-N-V), nl ; true )).
