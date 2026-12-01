#!/bin/sh

# A module file named on the command line gives user its exports, as in SWI and Scryer, so -g needs no Module: prefix.

TPL=${TPL:-./tpl}

timeout 60 $TPL -q tests/sundry/consult_module_imports/cmi_m.pl -g 'cmi_hello, halt' </dev/null 2>&1
