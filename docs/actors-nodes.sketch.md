# Sketch: `Id@Node` and Erlang-style nodes for library(actors)

A rough idea, not a design. Aim: actors in different tpl processes or machines send, monitor, link and spawn as if local, with Erlang's distribution model and Web Prolog's Pid shape.

## Nodes

- `node_start(Name, Opts)` makes this tpl a node called e.g. `'alpha@hal'`, Erlang's form (quoted, as `@` is in the name). Options: `port(P)`, `cookie(C)`, `tls(...)`.
- `node_self/1`, `nodes/1` (connected nodes), `node_connect/1,2`, `node_disconnect/1`.
- `node_monitor(Node)` sends `nodedown(Node)` when the connection is lost.
- Finding a node: in the first version, by an explicit `address(Host:Port)` in `node_connect/2`. Later, a small port mapper (as Erlang's EPMD) run by the first node on a host, or the old "uncle" multicast discovery for a LAN.

## Pids

- A remote Pid is `Id@Node`, e.g. `42@'alpha@hal'`. `Id` is the remote integer, whose top bits already say which thread's scheduler gets it.
- A registered name works the same way: `Name@Node`, Erlang's `{Name, Node} ! Msg`.
- **The main decision.** The transport can't tell a Pid from an integer inside a message. So, once a node has started, `actor_self/1` and `actor_spawn/2,3` should hand out `Id@Node`, and every local call should accept `Id@Self` as `Id`. The alternative, integers locally that a program converts before sending one off-node, puts the burden on every program.
- In `actors.pl` most of this is one new branch in `'$actor_resolve'/3`: `Id@Self` resolves to `Id`, and any other `X@Node` is routed to that node.

## Wire

- One TCP connection per pair of nodes, opened on first use, with TLS optional (the `src/tls.h` shim already exists).
- Frames are canonical text terms ending in `.\n`, read back with `read_term/3`, as the old Trealla's network processes did. Variables arrive fresh, as a local send already copies.
- Handshake: `hello(Version, Node)`, then challenge and response with a shared cookie, signed with HMAC. `crypto_data_hash/3` has HMAC only in builds with TLS; exposing the built-in SHA-1's HMAC (`src/sha1.c`) as SWI's `hmac_sha/4` would let nodes without TLS do it too.
- Control terms: `send(To, From, Msg)`, `reg_send(Name, From, Msg)`, `spawn(Ref, From, Goal, Opts)` with its reply, `link`, `unlink`, `exit(From, To, Reason)`, `monitor(Ref, From, To)`, `demonitor(Ref)`, `down(Ref, Pid, Reason)`, `tick`.

## Inside tpl

- All in Prolog for a start, as `library(actors/nodes)`: a listener task, plus a reader task and a writer actor per connection, on one node thread. Tasks already park on a socket's descriptor with `poll()`, so no thread is needed per connection.
- Monitors and links on a remote Pid are recorded against its connection. When the connection drops, each watcher gets `down(Ref, Pid, noconnection)`, or the exit signal `noconnection`: Erlang's rule.

## Semantics, as Erlang

- A send to a remote Pid is asynchronous and never fails. Messages between any two actors keep their order.
- `actor_spawn(Goal, Pid, [node(N)])` waits for the remote Pid. The goal runs in code already loaded on that node; nothing ships code.
- `actor_call/3,4` works unchanged, since it is a monitor, a send and a receive.
- `actor_send_after/4` to a remote Pid keeps its timer locally and sends when it fires.

## Left out of a first version

- A global name registry.
- Code shipping: Web Prolog's `src_text` option.
- Sandboxing remote goals. The cluster is trusted, as in Erlang; library(sandbox) could come later.
- Erlang's wire format (ETF).
- A WebSocket transport. With one, `Node` could be a `ws://` URI, which is where Web Prolog nodes could connect. Trealla has no library(http/websocket) yet: SHA-1 for its handshake is built in and `http_switch_protocol/2` hands over the socket, but the framing is still to write.

## To settle

- `@` is only a prefix operator in Trealla (`fy 100`, for mode declarations), and SWI 11, Scryer and GNU have no infix `@`. The library would declare `op(200, xfx, @)`; the prefix and infix forms can coexist, as `-` does.
- Atoms in remote messages grow the atom table, as in Erlang.
- WASI has no sockets, so there are no nodes there.
- Backpressure towards a slow node.

## Testing

A shell test that starts two tpl nodes on localhost, keeping its files in the current directory (the WASM runner sees only that), and skipping where there are no sockets.
