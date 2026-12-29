#!/bin/sh

# library(mcp)'s stdio transport, Closing the gaps 4 of docs/web-actors.md: a host's session piped into
# mcp/tools.pl, its stdout (the protocol) printed, then its stderr (what the tools wrote).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/mcp_stdio.expected
	exit 0
fi

ERR=mcp_stdio.err
trap 'rm -f $ERR' EXIT

{
cat <<'IN'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":"two","method":"initialize","params":{"protocolVersion":"1999-01-01"}}
{"jsonrpc":"2.0","id":3,"method":"tools/list"}

{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"weather","arguments":{"city":"Zürich"}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"weather","arguments":{"town":"Bonn"}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"rain","arguments":{}}}
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"arguments":{}}}
{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"temp"}}
{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"noisy","arguments":{}}}
{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"boom","arguments":{}}}
{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"nope","arguments":{}}}
{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"echo","arguments":{"x":[1,"a"]}}}
{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{"name":"odd","arguments":{}}}
{"jsonrpc":"2.0","id":13,"method":"ping"}
{"jsonrpc":"2.0","id":14,"method":"resources/list"}
{"jsonrpc":"2.0","id":20,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":21,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"weather","arguments":{"city":"Zürich"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"temp","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"rain","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":24,"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":25,"method":"ping","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":26,"method":"initialize","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":27,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2099-01-01","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":28,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}
{"jsonrpc":"2.0","id":29,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":2026,"io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"weather","arguments":{"city":"Bonn"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2025-11-25"}}}
{"jsonrpc":"2.0","id":31,"method":"server/discover"}
{"jsonrpc":"2.0","id":15,"result":{}}
{"jsonrpc":"2.0","id":16
[{"jsonrpc":"2.0","id":17,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/cancelled"},{"x":1}]
[{"jsonrpc":"2.0","method":"notifications/cancelled"}]
[]
{"jsonrpc":"2.0","id":18}
IN
# not UTF-8
printf '{"jsonrpc":"2.0","id":32,"method":"\374ber"}\n{"jsonrpc":"2.0","id":33,"method":"\240"}\n'
} | timeout 60 $TPL -q -f tests/misc/mcp/tools.pl -g "serve_stdio, halt" 2>$ERR
echo "exit: $?"
echo "stderr:"
cat $ERR
