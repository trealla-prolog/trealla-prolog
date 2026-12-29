:- dynamic(d/1).
:- if(\+ tm_version(2)).
:- table d/1.
:- endif.
d(1).
