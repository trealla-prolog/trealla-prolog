:- module(ring_b, [ring_b/1]).
:- sleep(0.05).
:- use_module(ring_a).

ring_b(X) :- ring_a:a(X).
:- sleep(0.05).
b(2).
