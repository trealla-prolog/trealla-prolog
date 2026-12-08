#!/bin/sh

# write/1 and the like no longer flush a regular file opened to write or append after every term, as in SWI.
# What was written must still reach the file on close, flush_output/1, halt and an uncaught error,
# and update mode, where stdio needs a flush between a write and a read, still gets one.

TPL=${TPL:-./tpl}
F=tmp_file_write_buffering.txt

trap "rm -f $F" EXIT

"$TPL" -q -f -g "open('$F', write, S), write(S, closed), nl(S), close(S), halt"
cat $F
"$TPL" -q -f -g "open('$F', append, S), writeq(S, 'on halt'), nl(S), halt"
cat $F
"$TPL" -q -f -g "open('$F', write, S), set_output(S), print(f(x)), nl, halt(3)"
echo "exit $?"
cat $F
"$TPL" -q -f -g "open('$F', write, S), write_canonical(S, uncaught), nl(S), throw(oops)" >/dev/null 2>&1
echo "exit $?"
cat $F
"$TPL" -q -f -g "open('$F', write, W), write(W, 'flushed.'), flush_output(W), open('$F', read, R), read(R, T), writeq(T), nl, halt"
printf 'abc\n' > $F
"$TPL" -q -f -g "open('$F', update, S), write(S, 'X'), get_char(S, C), writeq(C), nl, close(S), halt"
cat $F
