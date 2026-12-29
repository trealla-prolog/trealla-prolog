two(1).
:- dynamic(both/1).
:- initialization(( findall(X, two(X), L), assertz(note(two(L))) )).
:- meet.
two(2).
:- meet.
:- if(fail).
two(wrong).
:- else.
two(3).
:- meet.
:- endif.
two(4).
