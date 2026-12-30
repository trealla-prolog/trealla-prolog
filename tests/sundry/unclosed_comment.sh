#!/bin/sh

# A comment never closed was an error "parsing number" at the file's last line, and none at all if the file ended with
# its /*. It is reported by the line it starts on, from a stream too.

TPL=${TPL:-./tpl}
F=tmp.unclosed_comment.pl

t() {
	printf "$1" > $F
	"$TPL" -q -f -g "catch(consult('$F'), E, (print(E), nl)), (catch(a(X), _, fail) -> print(X) ; write(none)), nl, halt" </dev/null 2>&1
	"$TPL" -q -f -g "open('$F', read, S), load_files(id, [stream(S)]), halt" </dev/null 2>&1
	"$TPL" -q -f -g "open('$F', read, S), repeat, catch(read(S, T), error(T, _), true), print(T), nl, T == end_of_file, halt" </dev/null 2>&1
}

t 'a(1).\n/*'
t 'a(1).\n/* b(2).\n\nc(3).\n'
t 'a(1). /* b(2). *'
t 'a(1).\nb(2) /*\n'
t '/*/'
t 'a(1).\n/* closed */ /**/'
rm -f $F
