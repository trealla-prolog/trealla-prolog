:- use_module(library(clpz)).
:- use_module(library(files)).

% clpz expands X in 1..9 to integer(X) -> between:between(1,9,X) ; ...
in_range(X) :- X in 1..9.

% Loading library(files) makes files a real module, so M:assertz and retract(M:G) agree
files_db(R) :- files:assertz(noted(a)), ( retract(files:noted(a)) -> R = retracted ; R = none ).
