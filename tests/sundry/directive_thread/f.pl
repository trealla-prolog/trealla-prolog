self(X) :- current_prolog_flag(threads, true), !, thread_self(X).
self(loader).
mail(X) :- current_prolog_flag(threads, true), !, thread_self(T), thread_send_message(T, hello), thread_get_message(X).
mail(hello).

:- self(X), writeq(X), nl.
:- nb_getval(from, X), writeq(X), nl, nb_setval(from, directive).
:- mail(X), writeq(X), nl.
:- initialization((self(X), writeq(init(X)), nl)).
:- throw(printed).
