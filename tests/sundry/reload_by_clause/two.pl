:- multifile([rc_hook/1, rc_dyn/1]).
:- dynamic(rc_dyn/1).
rc_hook(two).
rc_dyn(two).
rc_m:rc_shared(two).
