:- multifile([rc_hook/1, rc_dyn/1]).
:- dynamic([rc_dyn/1, rc_count/1]).
:- findall(X, rc_hook(X), L), write(loading(L)), nl.
rc_hook(one(1)).
rc_hook(one(2)).
rc_dyn(one).
:- retractall(rc_count(_)), assertz(rc_count(0)).
