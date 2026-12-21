% listing/1 with no module listed from the module of the last clause tried, q->st.dbe, from any module and perhaps
% freed: after clause(lcm_m:lcm_foo(_), _) it listed lcm_m's lcm_baz, and after a run of retracts it crashed.

:- initialization(main).
:- dynamic(zz/1).

lcm_baz(in_user).

loop(0) :- !.
loop(N) :- N1 is N - 1, loop(N1), assertz(zz(N)), retract(zz(N)).

main :-
	consult('listing_calling_module/lcm_m'),
	clause(lcm_m:lcm_foo(_), _),
	listing(lcm_baz),
	loop(600),
	listing(lcm_baz).
