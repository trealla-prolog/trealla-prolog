#!/bin/sh

# tftp_serve/3 caught any error a request raised and said nothing, so a server whose replies could not be sent looked
# like one ignoring every request. It reports each now, as http_server does, and goes on serving. A client that
# answers the first block with an ERROR packet makes the server's transfer raise tftp_error.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

DIR=tmp_tftp_serve
ERR=tmp_tftp_serve.err
PORT=$((40000 + $$ % 20000))

trap "rm -rf $DIR $ERR; kill \$SERVER 2>/dev/null" EXIT

mkdir -p $DIR
printf 'hello\n' > $DIR/hello.txt

$TPL -q -g "use_module(library(tftp)), tftp_serve('$DIR', $PORT)" >/dev/null 2>$ERR </dev/null &
SERVER=$!

timeout 30 $TPL -q -g "
	use_module(library(socket)), use_module(library(lists)),
	atom_codes('hello.txt', F), atom_codes(octet, M),
	append([[0,1], F, [0], M, [0]], Rrq),
	udp_socket(S),
	Get = (between(1, 25, _), udp_send(S, Rrq, ip(127,0,0,1):$PORT, [encoding(octet)]),
		udp_receive(S, [0,3,0,1|_], From, [timeout(200), encoding(octet), as(codes)])),
	copy_term(Get, Again),
	once(Get),
	atom_codes(stop, Text), append([[0,5,0,0], Text, [0]], Abort),
	udp_send(S, Abort, From, [encoding(octet)]),
	sleep(0.3),
	once(Again),
	write('served again after the error'), nl,
	halt" </dev/null

sleep 0.3
sed "s/:[0-9][0-9]*\$/:PORT/" $ERR
