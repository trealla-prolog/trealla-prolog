% It imports nothing, so what user imports is not its own to clear

:- module(clears, [clears/1]).

clears(G) :- retractall(G).
