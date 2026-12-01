#!/bin/sh

# Scryer keeps argv/1, raw_argv/1, getenv/2 and the like in library(os); they are built in here, so loading it must not warn.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

TMPPL=tmp_library_os.pl

trap "rm -f $TMPPL" EXIT

cat > $TMPPL <<'END'
:- use_module(library(os), [argv/1, raw_argv/1]).
:- use_module(library(os)).
END

$TPL -q -f $TMPPL -g "argv(A), length(A, N), write(N), nl, halt" -- a b 2>&1
