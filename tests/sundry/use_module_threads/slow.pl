:- module(slow, [first/1, last/1]).

first(1).
:- sleep(0.1).
last(2).
