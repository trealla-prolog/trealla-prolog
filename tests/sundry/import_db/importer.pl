:- module(importer, [importer_clears/1]).
:- use_module(facts).

importer_clears(X) :- retractall(fact(X)).
