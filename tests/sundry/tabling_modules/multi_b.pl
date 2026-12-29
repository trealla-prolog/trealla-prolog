:- multifile(m/1).
m(X) :- m(Y), Y < 3, X is Y+1.
