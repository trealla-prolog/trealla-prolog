:- module(ring_a, [ring_a/1]).
:- sleep(0.05).
:- use_module(ring_b).

ring_a(X) :- ring_b:b(X).
:- sleep(0.05).
a(1).
