#!/bin/sh

# Standard descriptors that are closed, by whoever ran tpl or by its own --daemon, or that can't be written. A closed
# one went to the next file or socket opened, which then got what was printed (std_fds/main.pl); and an error writing
# standard output or error named '$stream'(0), standard input.

TPL=${TPL:-./tpl}
P=std_fds_$$_
trap 'rm -f $P*' EXIT

files() {
	i=0
	while [ ! -e ${P}done ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
	for n in 1 2 3; do echo "$1: file $n: $(tr '\n' ' ' <$P$n)"; done
	rm -f $P*
}

timeout 30 $TPL -q -f tests/misc/std_fds/main.pl -g "main($P), halt" </dev/null >/dev/null 2>&-
files "error closed"
timeout 30 $TPL -q -f tests/misc/std_fds/main.pl -g "main($P), halt" <&- >&- 2>&-
files "all closed"
timeout 30 $TPL -d -q -f tests/misc/std_fds/main.pl -g "main($P), halt" </dev/null >/dev/null 2>&1
files "daemon"

echo "input closed: $(timeout 30 $TPL -q -f -g "read(X), print(X), halt" <&- 2>&1)"

W="flush_output(S)), error(E, _), true)"
echo "error unwritable: $(timeout 30 $TPL -q -f -g "S = user_error, catch((write(S, x), $W, print(E), halt" </dev/null 2</dev/null)"
echo "output unwritable: $(timeout 30 $TPL -q -f -g "S = user_output, catch((write(S, x), $W, print(user_error, E), halt" 2>&1 </dev/null 1</dev/null)"
