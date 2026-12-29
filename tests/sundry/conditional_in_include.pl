% An endif, or an if left open, in an included file is its own: as in SWI-Prolog it is reported, and the including file's
% conditionals go on as they were. The one here ended that file's.

:- initialization(main).

:- if(true).
:- include('conditional_in_include/endif').
a(1).
:- else.
a(2).
:- endif.
:- include('conditional_in_include/if').
a(3).

main :- findall(X, a(X), L), writeq(L), nl, findall(X, b(X), L2), writeq(L2), nl.
