% The initialization/1 goals of a module whose name needs quotes were never run, nor was what is imported from it known
% to be: its name was put unquoted in the text of the goal and of the property.

:- use_module('quoted_module_name/capital').
:- use_module('quoted_module_name/quote').
:- initialization((a(X), b(Y), writeq(X-Y), nl)).
:- initialization((member(P, [a(_), b(_)]), predicate_property(P, imported_from(M)), writeq(M), nl, fail ; true)).
