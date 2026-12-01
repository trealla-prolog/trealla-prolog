#!/bin/sh

# use_module of a stand-in library (between, files...) created no module, so between:G printed "Info: created module 'between'" from a clause body and raised existence_error from -g.

TPL=${TPL:-./tpl}

timeout 60 $TPL -q -g 'nosuch:between(1,2,_)' -g halt </dev/null 2>&1
timeout 60 $TPL -q tests/sundry/pseudo_module_qualify/pmq.pl -g 'findall(X, (member(X, [0,5,10]), in_range(X)), L), write(L), nl, files_db(R), write(R), nl, halt' </dev/null 2>&1
timeout 60 $TPL -q -g 'use_module(library(between)), findall(X, between:between(1,3,X), L), write(L), nl, halt' </dev/null 2>&1
