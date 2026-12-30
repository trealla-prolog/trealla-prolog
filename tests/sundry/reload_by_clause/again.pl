:- multifile(rc_step/1).
rc_step(b1).
rc_step(b2) :- rc_again, X = f(b2, "text"), X = f(b2, _).
rc_step(b3).
