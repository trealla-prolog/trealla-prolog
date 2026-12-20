#!/bin/sh

# A query ending without unwinding, out of memory or by '$abort', ran no catch/3 handler to cancel its
# call_with_time_limit/2 timer, which then fired in the thread's next query.

TPL=${TPL:-./tpl}

printf '%s\n' "call_with_time_limit(0.2, '\$abort')." 'sleep(0.5), write(after), nl.' \
	"call_with_time_limit(0.2, (call_with_time_limit(5, '\$abort')))." 'sleep(0.5), write(nested), nl.' \
	'call_with_time_limit(0.2, sleep(1)).' 'write(timed_out_before), nl.' | timeout 30 $TPL -q -f 2>&1
