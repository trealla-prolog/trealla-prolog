% What it exports is its own, or the one it imported
:- module(exports, [s/1, d/1]).
:- use_module(lib).
s(exports).
