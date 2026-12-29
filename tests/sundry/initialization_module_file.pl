% The initialization/1 goals of a module file that ensure_loaded/1 reads were never run: they were left for the load
% still going on, which looked for them in its own module. As before, those of a file with no module run after it all.

:- write(loading), nl.
:- ensure_loaded('initialization_module_file/m').
:- write(loaded), nl.
:- initialization((in_m(X), write(X), nl)).
