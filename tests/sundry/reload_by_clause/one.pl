:- multifile([rc_hook/1, rc_dyn/1]).
:- dynamic([rc_dyn/1, rc_count/1]).
:- findall(X, rc_hook(X), L), write(loading(L)), nl.
rc_hook(one(1)).
rc_hook(one(2)).
rc_dyn(one).
rc_own(X, Y) :- ( X > 1 -> Y = big ; Y = small ).
:- retractall(rc_count(_)), assertz(rc_count(0)).
rc_m:rc_ext(1).
rc_m:rc_ext(X) :- X = 2, rc_own(X, big).
rc_m:rc_shared(one).
