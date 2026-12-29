% The initialization/1 goals after one that throws are run, as in SWI-Prolog: they were left for the next file loaded
% into the module to run. So were those given before a module/2 directive.

:- initialization((write(first), nl)).
:- initialization(throw(thrown)).
:- use_module('initialization_after_throw/late').
:- initialization((write(last), nl)).
