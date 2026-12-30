#!/bin/sh

# A module or user file that stops defining or declaring a name of its own when it is loaded again has the import of
# that name back, and one that comes to define it has its own. What the file no longer declares isn't its own still.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

LIB=tmp_mor_lib.pl
MOD=tmp_mor_mod.pl
DRV=tmp_mor_drive.pl

trap "rm -f $LIB $MOD $DRV" EXIT

printf ':- module(tmp_mor_lib, [s/1]).\ns(lib).\n' > $LIB

cat > $DRV <<'EOF2'
:- initialization(main).

use(':- use_module(tmp_mor_lib).\n').
own('s(own).\n').
dyn(':- dynamic(s/1).\n').
multi(':- multifile(s/1).\n').
meta(':- meta_predicate(s(0)).\n').

try(M, V1, V2) :-
	format("~w ~w ~w:", [M,V1,V2]),
	forall(member(V, [V1,V2,V2]), ( load(M, V), show )),
	nl.

load(M, V) :-
	open('tmp_mor_mod.pl', write, S),
	( M = module -> write(S, ':- module(tmp_mor_mod, [go/1]).\n') ; true ),
	forall(member(P, V), ( G =.. [P,T], G, write(S, T) )),
	write(S, 'go(L-P) :- findall(X, s(X), L), ( predicate_property(s(_), dynamic) -> P = dynamic ; P = static ).\n'),
	close(S),
	consult(tmp_mor_mod).

show :- catch(go(L), error(E, _), L = E), write(' '), writeq(L).

main :-
	forall(member(M, [module,user]), (
		try(M, [use,own], [use]), try(M, [own,use], [use]), try(M, [use], [use,own]), try(M, [use], [own,use]),
		try(M, [use,dyn], [use]), try(M, [dyn,use], [use]), try(M, [dyn,use], [use,own]), try(M, [multi,use], [use]),
		try(M, [dyn,use], [dyn,use,own]), try(M, [own], [use]), try(M, [use,meta], [use]), try(M, [use,meta,own], [use])
	)),
	halt.
EOF2

timeout 60 $TPL -q $DRV </dev/null 2>/dev/null

# Said once each way, and not of a library's own

printf ':- module(tmp_mor_mod, []).\n:- use_module(tmp_mor_lib).\ns(own).\nlast(_, own).\n:- use_module(library(lists)).\n:- use_module(library(clpz)).\n' > $MOD
timeout 60 $TPL -q -f -g halt $MOD </dev/null 2>&1
