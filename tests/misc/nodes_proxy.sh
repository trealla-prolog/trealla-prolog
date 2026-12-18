#!/bin/sh

# Nodes through a reverse proxy: node A (nodes/proxy_main.pl, port 3458) reaches B (nodes/peer.pl), which listens at
# 127.0.0.1:3456/node, through nginx at ws://127.0.0.1:3457/b/node, the URL B is named by. nginx gets a config of its
# own in a temporary folder, with a 4 s idle limit on WebSockets. Not run in CI, which has no nginx.
# Where there are no threads or no nginx it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}
NGINX=$(command -v nginx)

if [ -z "$NGINX" ] || ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes_proxy.expected
	exit 0
fi

DIR=$(mktemp -d)
cat > "$DIR/nginx.conf" <<EOF
worker_processes 1;
pid $DIR/nginx.pid;
error_log $DIR/error.log;
events { worker_connections 64; }
http {
	access_log off;
	client_body_temp_path $DIR/client_body;
	proxy_temp_path $DIR/proxy;
	fastcgi_temp_path $DIR/fastcgi;
	uwsgi_temp_path $DIR/uwsgi;
	scgi_temp_path $DIR/scgi;
	map \$http_upgrade \$connection_upgrade { default upgrade; '' close; }
	server {
		listen 127.0.0.1:3457;
		location /b/node {
			proxy_pass http://127.0.0.1:3456/node;
			proxy_http_version 1.1;
			proxy_set_header Upgrade \$http_upgrade;
			proxy_set_header Connection \$connection_upgrade;
			proxy_set_header Host \$host;
			proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
			proxy_read_timeout 4s;
			proxy_send_timeout 4s;
		}
	}
}
EOF
RUN="$NGINX -p $DIR -e $DIR/error.log -c $DIR/nginx.conf"

B=
trap 'kill -9 $B 2>/dev/null; $RUN -s stop 2>/dev/null; sleep 0.2; rm -rf "$DIR"' EXIT

$RUN || exit 1

# Started from a subshell, so it isn't this shell's job.

B=$($TPL -q -f tests/misc/nodes/peer.pl -g "peer_behind(3456, '/node', 'ws://127.0.0.1:3457/b/node', 2)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 80 $TPL -q -f tests/misc/nodes/proxy_main.pl -g "main('$RUN')" </dev/null 2>&1
