one(1).
:- dynamic(both/1).
:- initialization(( findall(X, one(X), L), assertz(note(one(L))) )).
:- meet.
one(2).
:- if(true).
:- meet.
one(3).
:- meet.
:- else.
one(wrong).
:- endif.
one(4).
:- assertz(both(one)).
:- wait_for_end.
one(5).
