#!/bin/sh

# The conditional stack lived on the module, so :- module/2 inside an :- if left the if open on the loading module and
# its :- endif fell on the new one: "endif without if" for the module file, "unterminated" for the file that loaded it.
# A real stray endif or an if left open in a module file is still reported, against that file.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

trap "rm -f tmp_mif_*.pl" EXIT

printf ':- if(true).\n:- module(tmp_mif_a, [p/1]).\np(a).\n:- endif.\n' > tmp_mif_a.pl
printf ':- if(fail).\n:- module(tmp_mif_x, [p/1]).\np(x).\n:- else.\n:- module(tmp_mif_b, [p/1]).\np(b).\n:- endif.\n' > tmp_mif_b.pl
printf ':- module(tmp_mif_c, [p/1]).\np(c).\n:- endif.\n' > tmp_mif_c.pl
printf ':- module(tmp_mif_d, [p/1]).\n:- if(true).\np(d).\n' > tmp_mif_d.pl

for m in a b c d; do
	printf ':- use_module(tmp_mif_%s).\n:- if(true).\n:- initialization((p(X), write(%s(X)), nl)).\n:- endif.\n' $m $m > tmp_mif_use.pl
	"$TPL" -q -f -g halt tmp_mif_use.pl 2>&1 < /dev/null | sed 's|, [^ ]*/|, |'
done

printf ':- use_module(tmp_mif_a).\n:- use_module(tmp_mif_b).\n:- if(true).\n:- use_module(tmp_mif_a).\n:- initialization((p(X), write(twice(X)), nl)).\n:- endif.\n' > tmp_mif_use.pl
"$TPL" -q -f -g halt tmp_mif_use.pl 2>&1 < /dev/null | sed 's|, [^ ]*/|, |'
