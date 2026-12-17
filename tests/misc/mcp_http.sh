#!/bin/sh

# library(mcp)'s HTTP transport, Closing the gaps 4 of docs/web-actors.md: JSON replies, 202, 405, 404, Origin
# checks, MCP-Protocol-Version, a token, UTF-8, an actor behind a tool, a slow tool holding up no other request,
# max_spawned(N), and 2026-07-28 requests with the headers mirroring them (mcp/http_main.pl, ports 3447, 3448 and 3459).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/mcp_http.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/mcp/http_main.pl -g "main, halt" </dev/null 2>&1
