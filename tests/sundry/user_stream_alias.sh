#!/bin/sh

# user as a stream, as in SWI: user_output to write to and user_input to
# read from, unless a stream has that alias itself. close/1 and is_stream/1
# don't take it, and strict_iso leaves it unknown. LPTP's SWI adapter
# writes to user, which was existence_error(stream,user).

TPL=${TPL:-./tpl}
TMP=tmp_user_stream_alias.txt

trap "rm -f $TMP" EXIT

printf 'foo(bar).\nxyz' | "$TPL" -q -f tests/sundry/user_stream_alias/probe.pl -g 'main, halt'
