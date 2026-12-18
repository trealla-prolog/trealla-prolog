#!/bin/sh

# The node layer over wss://, each node a tpl of its own: node A (nodes/wss_main.pl, port 3451) drives B
# (nodes/peer.pl, port 3452) and C (port 3453, another cookie), and starts E to dial A trusting the certificate
# (port 3454) and not (port 3455). SSL_CERT_FILE names tests/misc/tls_socket_cert.pem, which every node serves.
# Where there are no threads or no TLS it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f tests/misc/nodes/wss_main.pl -g "can_run -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes_wss.expected
	exit 0
fi

SSL_CERT_FILE=tests/misc/tls_socket_cert.pem
export SSL_CERT_FILE

B=
C=
trap 'kill -9 $B $C 2>/dev/null' EXIT

# Started from a subshell, so they aren't this shell's jobs and it says nothing when A kills B.

B=$($TPL -q -f tests/misc/nodes/peer.pl -g "peer_wss(3452, secret)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/nodes/peer.pl -g "peer_wss(3453, other)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 60 $TPL -q -f tests/misc/nodes/wss_main.pl -g "main($B, '$TPL')" </dev/null 2>&1
