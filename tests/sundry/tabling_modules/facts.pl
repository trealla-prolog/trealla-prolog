:- dynamic(user:tm_version/1).
:- if(user:tm_version(2)).
fact(b).
:- else.
fact(a).
:- endif.
