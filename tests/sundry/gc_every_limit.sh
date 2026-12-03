#!/bin/sh

# TPL_GC_EVERY stress runs collect every Nth goal however often an inference limit is set and taken down: as many
# collections follow call_with_inference_limit/3 as follow true. Where the environment doesn't reach tpl, both are none.

TPL=${TPL:-./tpl}

count() {
	TPL_GC_EVERY=97 timeout 10 $TPL -q -f -g "$1, forall(between(1, 5000, _), true), statistics(garbage_collection, [C|_]), write(C), nl, halt" </dev/null 2>&1
}

a=$(count true)
b=$(count "call_with_inference_limit(true, 100, _)")
[ "$a" = "$b" ] && echo same || echo "differ: $a after true, $b after call_with_inference_limit/3"
