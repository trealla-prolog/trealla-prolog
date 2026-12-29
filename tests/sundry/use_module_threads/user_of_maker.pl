:- module(user_of_maker, [use_maker/1]).
:- use_module(maker).

use_maker(X) :- made(X).
