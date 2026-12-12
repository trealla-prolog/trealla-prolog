# Sketch: `Id@Node` and Erlang-style nodes for library(actors)

A rough idea, not a design. Aim: actors in different tpl processes or machines send, monitor, link and spawn as if local, with Erlang's distribution model and Web Prolog's Pid shape.

Revised for v4.1.0. The first sketch (10 December) had to build its own framing over TCP. library(http/websocket) now does the framing in C, TLS, pings, close codes and flow control, and `hmac_sha/4` is in every build. So the transport is one WebSocket per pair of nodes, and the whole layer can be Prolog.

## Nodes are URLs

- `node_start(Opts)` serves `ws://Host:Port/node`, or `wss://` with `ssl([...])`. Options: `port(P)`, `path(P)`, `cookie(C)`, `ssl(SSL)`, `tick(Secs)`, and `name(URL)` for the name others should use, by default made from the host name and port.
- A node's name is that URL, as in Web Prolog: `42@'ws://hal:3060/node'`. Erlang's `alpha@hal` names need a port mapper (EPMD) to find the port. A URL says where to connect, so there is no mapper and `node_connect/1` needs no address.
- A node may be reached by several URLs (localhost, a host name, an address). The handshake carries the node's own name, and a connection opened by another URL records that URL as an alias, so Pids always carry the one name.
- `node_self/1`, `nodes/1`, `node_connect/1`, `node_disconnect/1`, `node_monitor/1` (sends `nodedown(Node)` when the connection goes), `node_stop/0`.

## Pids

- The main decision stands: once a node has started, `actor_self/1` and `actor_spawn/2,3` hand out `Id@Node`, and every local call takes `Id@Self` as `Id`. Integers still work locally.
- The catch: an integer Pid inside a message sent off-node names some other actor there, or none, and nothing can tell. Local actors are caught out too: once a node is up, a dying actor names itself `Id@Self`, so a supervisor started earlier, holding its children as integers, would match none of their exits, and `'$sup_msg'/4` would stop its whole tree at the first crash. So `node_start` refuses, with a permission error, once any actor has been spawned, and a program starts its node in its first directive.
- In the `tpl-node` dialect, a registered name is `Name@Node`, Erlang's `{Name, Node}`, for sends, calls and monitors; the far node resolves it. `actor_whereis(Name@Node, Pid)` asks it.
- Refs become `'$ref'(Me@Self, N)`, so they stay unique across nodes.

## Wire

- One WebSocket per pair of nodes, opened by the first send, link, monitor or spawn that needs it (Erlang also connects on first use). Subprotocol `tpl-node.1`, which names both the dialect and its version (see Co-existing with Web Prolog).
- The library doesn't refuse a subprotocol mismatch by itself: the client accepts a 101 that names no subprotocol, and the server upgrades with none when nothing offered matches. So the accepting node answers 400 before upgrading when a request offers nothing it speaks, and the connecting node closes with 1002 if `ws_property(WS, subprotocol(null))`.
- The upgrade handler answers 403 to any request with an `Origin` header. Browsers always send one and nodes never do, so no web page a node's user visits can open a node connection. This is the check the library's docs ask of any server browsers can reach.
- Handshake after the 101, in Erlang's order, the connecting node proving itself first:
  - the accepting node sends `challenge(Version, Name, Na)`;
  - the connecting node answers `reply(Name, Nc, Mac)`;
  - only once that checks out does the accepting node send its own `Mac`.

  Each `Mac` is the HMAC, under the shared cookie, of the sender's role (`connect` or `accept`), both nodes' names and both nonces, by `hmac_sha/4` with SHA-1, which builds without TLS have too. If each side simply answered the other's nonce, a node would sign any nonce sent to it before the sender had proved anything: an attacker could open a second connection, send it the nonce from the first, and hand in its answer on the first. The role and nonces stop that, and the names stop a node being tricked into connecting elsewhere and having its answer relayed. The cookie never goes on the wire, so `ws://` is fine on a trusted LAN; `wss://` for anything else. A wrong answer closes with 1008.
- Each message is one text frame: `ws_send(WS, prolog(T))` writes it canonically, and the reader takes it back with `ws_receive(WS, M, [format(prolog)])`. Variables arrive fresh, and shared ones stay shared. Attributes and cyclic terms aren't carried.
- Control terms: `send(To, Msg)`, `exit(From, To, Reason)`, `link(From, To)`, `unlink(From, To)`, `monitor(Ref, From, To)`, `demonitor(Ref)`, `down(Ref, Pid, Reason)`, `spawn(Ref, From, M:Goal, Opts)` and its reply, `whereis(Ref, From, Name)` and its reply, `tick`.
- Liveness: each side sends a `tick` term every `Tick/4`, and the reader's stream has `timeout(Tick)`, so a silent peer is down after about `Tick`, by default 60 s, Erlang's `net_ticktime`. Ticks are ordinary messages, not WebSocket pings, because `ws_receive` answers a ping itself, which would make the reader write (see Inside tpl).
- `node_disconnect/1` closes with 1000. A peer that goes away shows as a close, end of file or a read error; any of them is a node down.

## Inside tpl

- `library(actors/nodes)`, in Prolog. No C is expected.
- Listening: `node_start` runs `http_server/2` in a detached thread (it blocks, serving one request at a time), with the upgrade handler at the path. Its `timeout(T)` on reading a request, 60 s by default, stops a connection that sends nothing from holding up every other node's. Each accepted connection runs in a thread of its own, as `http_upgrade_to_websocket/3` already arranges. An outgoing one, from `http_open_websocket/3`, gets a thread too. Either way that thread is the connection's only reader: it does the handshake, then reads a term, acts on it locally and loops. A node has a handful of connections, so a thread each is cheap.
- No writer actor. An actor sending to a remote Pid calls `ws_send/2` on the connection itself. The write turn keeps frames whole however many threads and tasks send, and one sender's frames go out in order on the one connection, so Erlang's ordering between any two actors holds. It also gives backpressure, the first sketch's open question: a task sending to a full socket parks until there is room, as Erlang suspends a process on a busy distribution port.
- A connection's reader never writes. Otherwise both nodes' readers could block writing while each side's sender held the write turn on a full socket, and neither would read again. So the reader passes any reply it owes (to a link or monitor of an actor already gone, or to `whereis`) to a small task of that connection on the `'$node'` thread, which also sends the ticks. A task parks on a full socket without holding up other connections.
- Remote spawns go to a `'$node'` thread actor that lives as long as the node, so the task actors it spawns don't end with a connection's thread. (Checked on v4.1.0: task actors a thread actor spawns run while it waits in `actor_recv`.) `thread(true)` still gives a spawned actor a thread of its own.
- Links and monitors that cross to a node are recorded against its connection, for the node-down rules below.
- Each connection has a dialect, chosen by its subprotocol: a module that writes and reads its terms and says what `X@Node` means there. A first version has one, `tpl-node`.

## Hooks in actors.pl

Each is a branch for a remote Pid:

- `'$actor_resolve'/3`: `Id@Self` resolves to `Id`; any other `X@Node` resolves to a remote target, whose `X` the connection's dialect reads.
- `actor_send/2`: a remote target goes to the connection. A send never fails, so a missing connection or a write error drops the message.
- `actor_link/1`, `actor_monitor/2`: recorded against the connection, with `link` or `monitor` sent. The far side records the watcher as a remote Pid, so its death path, which already does `actor_send(W, down(Ref, Me, R))`, answers over the wire unchanged.
- `'$actor_signal'/3`, `'$actor_kill'/3`, `actor_exit/2`: a remote target gets an `exit` term, and its node applies the trap rules. Today `'$actor_traps'/1` takes any Pid that isn't ours as trapping, which would turn a remote link's death into a message rather than a kill.
- The death path names the dead actor `Me@Self` while a node is up, so `down` and `exit` carry Pids the far side can route.
- `actor_send_after/4`: the C timer takes local integers only; a remote Pid goes the Prolog timer's way, firing locally.
- `actor_spawn/3` option `node(N)`: sends `spawn` to N's `'$node'` and waits for the Pid or the error. The far side makes `link(true)` and `monitor(Ref)` before the goal runs, as Erlang's `spawn_link` is atomic. The goal runs in code already loaded there.
- Links, monitors and spawn options made for a remote actor: `actor_link/1`, `actor_monitor/2` and `'$actor_spawn_opts'/2` take the watcher from `task_self/1`, so the reader and `'$node'` need versions that take it as an argument.
- `actor_call/3,4` is a monitor, a send and a receive, so it needs one change: the `'$from'(Me, Ref)` it sends takes `Me` from `task_self/1`, an integer, which a callee on another node would answer on its own node. It, and anything else that puts its own Pid in a message, takes `actor_self/1`'s `Id@Node` instead.
- `actor_recv/2` turns `from(Id@Self)` into `from(Id)`, as the C filter takes integers only.

## Node down, as Erlang

When a connection ends:

- each local actor linked to an actor on that node gets the exit signal `noconnection`, and dies unless it traps;
- each monitor a local actor holds on a Pid there answers `down(Ref, Pid, noconnection)`;
- links and monitors held from there on local actors are dropped;
- each `node_monitor/1` holder gets `nodedown(Node)`.

Messages in flight are lost. A later send connects again.

## Left out of a first version

- A global name registry, code shipping (Web Prolog's `src_text`), sandboxing remote goals (the cluster is trusted, as in Erlang), Erlang's wire format (ETF).
- A Web Prolog dialect. The Pid shape matches, but its nodes speak their own messages; see Co-existing with Web Prolog.
- Browsers as nodes. A page can open the WebSocket, but it would need a Prolog term reader and the cookie, and the `Origin` check refuses it.
- Builds without threads, such as Cosmopolitan: `http_upgrade_to_websocket/3` runs each connection inline there, one at a time, so a node could serve one peer. That waits on an HTTP server that runs each connection as a task. WASI has no sockets, so no nodes.

## Co-existing with Web Prolog

Web Prolog compatibility is neither a goal of a first version nor ruled out. trealla-port already runs Web Prolog's nodes on Trealla and talks to SWI nodes over WebSocket. These choices keep the two able to live in one tpl and, later, to talk:

- One process, two layers. Web Prolog's predicates (`spawn`, `!`, `receive`, `self`) don't clash with `actor_*` and `node_*`, and both can serve from one `http_server/2` at different paths. Web Prolog would be a library of its own, ideally over `library(actors)` and `library(http/websocket)`.
- A dialect per connection. A connecting node offers the subprotocols it speaks, and the far node takes the first it also speaks; the connection records which. The dialect writes and reads the terms, and says what `X@Node` means on that node, so this sketch's rule that an atom `X` is a registered name holds only for `tpl-node`. Nothing in `actors.pl` knows any dialect.
- An adapter for Web Prolog's dialect, if one is written, translates what is mechanical: `down/3`'s argument order, `noproc` for `no_process`, `noconnection` for `connection_closed`. Links only approximate. An Erlang link to a Web Prolog actor becomes a monitor each way, and Web Prolog's parent-to-child cleanup a monitor and `kill`. Trapping exits across the boundary is not the same, and the differences would be documented.
- What would close the door, and is avoided: a Pid shape other than `Id@URL`, a wire with no version, one meaning of `X@Node` for every node, and encoding built into `actors.pl`.
- If both sides later agree a shared protocol, it becomes `tpl-node.2` or another dialect, and older nodes keep working.

Web Prolog's wire format hasn't been read for this sketch, so how hard an adapter would be is unknown.

## To settle

- `@` is only a prefix operator in Trealla (`fy 100`, for mode declarations), and SWI 11, Scryer and GNU have no infix `@`. The library would declare `op(200, xfx, @)`; the prefix and infix forms can coexist, as `-`'s do.
- Only functor names are interned, so a peer's plain atoms cost the atom table nothing, but each new functor name in its messages stays for good. Unlike Erlang, where every atom does; a trusted cluster either way.
- Whether `tpl` should also take a node name on its command line, so a program needn't start its node itself.
- `from(Pid)` and remote senders. The C filter sees the sender of the last hop, so a message passed on by a reader shows the reader as its sender, and `from(Id@Node)` can't name a remote one. Either the reader delivers each message with its remote sender, a change in C, or `from/1` is documented as local only.
- `max_message_size` between nodes: 16 MB by default, and a bigger message closes the connection with 1009, which is a node down. Erlang has no limit. Probably a `node_start` option, unlimited between nodes that passed the handshake.
- Two nodes connecting to each other at once: keep one connection by comparing names, as Erlang does, and close the other before it is used.

## Testing

A shell test that starts two tpl nodes on localhost, over `ws://` and over `wss://` with tests/misc's certificate, keeping its files in the current directory (the WASM runner sees only that), and skipping where there are no sockets or threads. It covers sends and calls both ways, a remote spawn with a link, a monitor answering `noproc`, a wrong cookie, a nonce sent back on a second connection, a subprotocol mismatch, heavy traffic both ways for longer than `Tick`, `node_start` refused after an actor was spawned, and `nodedown` and `noconnection` when one node is killed. Windows again in the VM.
