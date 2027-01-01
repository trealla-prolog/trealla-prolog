# Trealla Web Actors

Trealla Web Actors is a platform for distributed agents. Each agent is a Prolog actor that can run on any machine. Agents send, link, monitor and spawn each other under Erlang's rules, over WebSockets, and reason in Prolog.

The positioning and Closing the gaps below are drafts (2026-12-14), and nothing in them is posted. The sandboxed level after them is a design of 2026-12-18, its decisions taken the same day, built on 2026-12-18 and 19. The design after that is the nodes layer, `library(actors/webnodes)`.

## Positioning

### The name

- **Trealla Web Actors** names the whole: `library(actors)` is the actor layer, and `library(actors/webnodes)` carries it between machines. "Nodes" stays the general concept, as in Erlang.
- It says what the thing is, and it doesn't borrow "Web Prolog", which is Trinity's.
- Check before using it in public. "Actors" is Apify's product term for its cloud programs, and "web actors" is a generic phrase. The Trealla prefix should keep it apart, but search first.

### Two platforms, two audiences

Trinity's Web Prolog, as read here, is built around people. Someone works at a shell or a notebook in a browser and talks to Prolog on the web. Its design follows from that: it ships source to the far side (`src_text`) and sandboxes the goals it runs.

Web Actors is built around programs. Agents run for a long time, talk to other agents rather than to a person, and fail and recover without anyone watching. Its design follows from that instead:

- Code is installed on each node, as in Erlang, until code loading (Closing the gaps, 3) is built.
- The cluster is trusted, and a shared cookie admits a node.
- Failure is handled by links, monitors and supervisors, and a lost node is reported to every actor that watched across it.

So the two meet the same web from different ends and need not compete. The door stays open to working with Trinity at the protocol level later. Both write Pids as `Id@URL`, a connection agrees its dialect by subprotocol, and nothing here closes that off (Co-existing with Web Prolog, below). One possible meeting point is a person in a Trinity notebook driving a cluster of Web Actors.

The line should be drawn by audience, not by how capable each is. Lager's own writing may pitch Web Prolog at agents too, so read how he describes it before drawing the line in public.

### Why actors fit agents

- **An agent is an actor.** It has private state, a mailbox and a goal of its own, and it acts on messages. That is the actor model with a different word.
- **Agents fail all the time.** A language model times out or returns junk, a host goes away, a tool raises. Erlang's answer is to let the agent crash and have a supervisor restart it, so failure handling isn't written into every agent. Web Actors keeps that answer across machines.
- **No broker in the middle.** Nodes connect to each other directly over WebSockets, so they can use the same ports, proxies and TLS as other web traffic. A `wss://` run between two machines has passed (Testing). Through a reverse proxy, nginx has been tested on one machine, outside CI (Testing).
- **Prolog is the reasoning, not just the glue.** A language model proposes and Prolog checks: a grammar, a constraint model or a planner accepts or rejects what the model wrote. `samples/gpt` already shows the pattern in small, since the grammar that wrote its training stories judges what the model writes.

### What an agent gets today

| Need | What provides it |
|---|---|
| A life and a mailbox | `actor_spawn/2,3`, `actor_send/2`, `actor_recv/1,2`, timers with `actor_send_after/4` |
| Request and reply | `actor_call/3,4`, `actor_reply/2`; `gen_server` and `gen_statem` for agents with explicit states |
| Failure handling | links, monitors, `actor_exit/2`, supervisors, `node_monitor/1` |
| Location | Pids are `Id@URL`; `Name@Node` sends; `actor_whereis/2` across nodes; spawning on another node with `node(N)`, its code sent by hash with `code(Modules)`; process groups with `pg_join/3` and `pg_members/2`, and `monitor_nodes/1` |
| Connections | a handshake with MACs over the URL dialled, keyed per peer, which guards only the handshake, so frames after it need `wss://`; trusted and restricted peers; incarnations, so a restarted node is told apart; two nodes dialling at once end with one connection |
| Language models | `library(llm)`, which works with any OpenAI-style server (llama.cpp, Ollama, vLLM, hosted): `llm_chat/3`, `llm_json/4` with a JSON schema for the reply, embeddings, and tool calls run by `llm_agent/4` |
| Other agent systems | `library(mcp)`, which serves `llm_agent/4`'s tools to MCP hosts over stdio or HTTP; `library(a2a)`, which serves an agent to A2A clients and calls other A2A agents, over JSON-RPC and HTTP+JSON (4) |
| Reasoning | DCGs, `clpz`, `clpb`, tabling, `glpk`, `nlopt` |
| Data and tools | HTTP client and server, JSON, `sqlite3`, `duckdb`, `postgres` |
| Deployment | one `tpl` binary with its Prolog libraries embedded; the FFI ones (`glpk`, `duckdb` and so on) need their C libraries |

The location and connection rows, `node_monitor/1`, tool calls and `library(mcp)` were built on branch `nodes`, and `library(a2a)` on branch `a2a`; both were merged into main on 2026-12-21.

A node that dies or is cut off gives `noconnection` to every link and monitor across it, and `nodedown` to `node_monitor/1` holders, as in Erlang.

### What the claim still needs

Each of these is a decision still to make, and each lists its options.

Closing the gaps, after the positioning, proposes a design for items 1 to 5, and all five are built: on branch `nodes`, but A2A, in 4, built there and then moved to branch `a2a`, both merged into main on 2026-12-21. The sandboxed level of 1 came after them, designed and built in *The sandboxed level*, after Closing the gaps. The options stay below as they were weighed.

1. **Trust model.** Today any node in the cluster may spawn any goal on any other, as in Erlang. That suits one owner's fleet of agents, but not agents from different owners.
   - Option: say so plainly, and pitch a platform for your own fleet.
   - Option: add credentials per peer, and run remote spawns from less-trusted peers through `library(sandbox)`'s `safe_goal/1`, which is already in the tree.
2. **Discovery.** There is no global registry. Agents find each other by node URL and registered name.
   - Option: a registry actor on a known node, as a library, in the manner of Erlang's `global` or `pg`.
   - Option: leave discovery to the application.
3. **Code on other nodes.** A remote spawn runs a goal whose code must already be loaded on the far node, so deploying an agent means installing code on each node.
   - Option: keep it that way.
   - Option: ship source as Web Prolog does. That only makes sense alongside the sandbox in item 1.
4. **Bridges to other agent systems.** MCP (Model Context Protocol) lets a model's host call tools, and A2A (Agent2Agent) lets agents from different frameworks talk.
   - Both are JSON-RPC over HTTP, and MCP also runs over stdio, so `library(http)` and `library(json)` cover the transport.
   - A Web Actors agent exposed through either becomes reachable from the mainstream agent tools.
   - Without one, the platform is an island.
5. **A tool-calling loop.** `library(llm)` accepts `tool` messages but has no helper for the loop where a model picks a tool and Prolog runs it. Agents would write that loop themselves today.
6. **Step 7.** The README and `help/1` entries. The runs are done: `ws://` and `wss://` between two machines and with Windows peers (Testing). Nothing should be called a platform until it's merged and documented. Done on 2026-12-17: the README's *Nodes* section, with an example run across two processes, its entry in the library list and a line in the features. `help/1` entries, and so rows in the reference table, were decided against.

### A demo to back it

Three nodes on one machine, all Prolog:

- **A planner** schedules tasks with `clpz`.
- **A writer** drafts text for each task through `library(llm)` and a local llama-server.
- **A checker** parses the writer's output with a grammar and rejects what fails.

A supervisor restarts the writer when it crashes on bad output. Killing the writer's node shows `noconnection` arrive and the work move elsewhere.

Built on 2026-12-21 as `samples/nodes`, run by `tpl -q demo.pl` there. It needs nothing installed, as decided: with no `LLM_BASE_URL` the writer drafts offline, with a drafter in Prolog that makes a small model's mistakes (days off by one, too long, no prefix, more than one line). The writer's node is killed with signal 9 after three notices, and with no writer left the planner spawns one on the checker's node with `code(writer)`, so the work moves to a node that had never loaded the code. Offline, a run takes about 10 s and repeats exactly. The model path was checked against a scripted stand-in server, not a real model. It isn't a CI test.

### Where this ends up

Options:

- a README section once step 7 is done;
- a site page;
- a Show and tell discussion with the demo.

The README section is written (2026-12-17), so it reaches the site when nodes merges to main, as `util/split_readme.py` splits README into the site's pages. A Show and tell post can now use the demo; it is posted only when asked.

## Closing the gaps

Proposed on 2026-12-14, and built the same day in the suggested order, but the sandboxed level of trust, built on 2026-12-18 and 19 (*The sandboxed level*), and A2A. Each item says what the build settled, then the proposal. Only code on other nodes (3) adds terms to the node wire. A review the same day found six faults and seven smaller points, all corrected here.

Suggested order:

1. the tool loop (5), which needs nothing else and makes the demo possible;
2. trust (1);
3. process groups (2);
4. MCP (4);
5. code on other nodes (3), the largest and the only wire change.

Step 7 is work, not design.

### 1. Trust: a key per peer, and levels

**Built** 2026-12-14, and the sandboxed level on 2026-12-18 and 19 (*The sandboxed level*), tested by `tests/misc/nodes_handshake.pl` and `tests/misc/nodes_trust.sh`. What the build settled:

- `node_start/1` takes `peers([peer(Pattern, Cookie, Level), ...])`. Pattern is a node URL, normalised, or text with `*` for any run of characters, its scheme and host lower-cased as a name's are, matched against the normalised name. The first entry that matches gives the key and level. With `peers(...)`, `cookie(C)` is optional: given, it is the key of every other peer, trusted; left out, every other peer is refused.
- Level is `trusted`, `restricted(Opts)` or, later, `sandboxed(Opts)` (*The sandboxed level*), with `names(Names)`, `entry_points(PIs)` (`Name/Arity` in `user`, or `M:Name/Arity`), `max_spawns(N)`, 16 by default, and `max_rate(R)`, 100 terms a second by default. The rate counts the terms a peer starts (sends, links, monitors, lookups, spawns, URL checks), not its answers. It is a token bucket per connection that holds one second's worth, and a term past it is dropped. A spawn still queued when its connection goes down gives its place under `max_spawns` back.
- Added to the proposal: a restricted peer may also send to and monitor the actors it spawned, so an entry point can be talked to. Those Pids are the only capabilities kept.
- A spawn from a restricted peer may carry only `link(true)`, `monitor(Ref)` and `trap_exit(true)`. `name(N)` is refused, as it could take a name on the allow list, and so is `thread(true)`. A refused spawn raises `permission_error(spawn, entry_point, PI)`, `permission_error(spawn, option, O)` or `resource_error(max_spawns)` on the caller.
- A refused `whereis` answers `permission_error(access, actor, Name)` in `whereis_reply`'s place for a Pid. That is the one new answer form, and an older tpl-node.1 node reads it as `none`. A refused link answers `noproc`, and a refused monitor `down` with `noproc`.
- The dialler, with no key for the name in the challenge, refuses with `no_key` and closes with 1008 "no key". It has nothing to hide, as it chose to dial.
- With `peers(...)`, plain `ws://` is allowed only with a loopback host (`localhost`, an IPv4 address in 127.0.0.0/8, `::1`) or one `ws_hosts(Patterns)` names, each a host with `*`. A dial elsewhere gives `refused(insecure)`, and the accepting side answers 403 before the upgrade. With `cookie(C)` alone nothing changes, as before.
- Building it found that `cookie(f(x))` raised `existence_error(procedure, string/1)`. It now raises `type_error(atom, f(x))`.

The proposal:

**What holds already.** Every control term's sender goes through `peer_pid/3`, which ties it to the connection's own peer, so a peer can't act as another node's actor. The levels below build on that.

**Only over `wss://`.**
- The MACs cover the handshake, not the frames after it.
- Over `ws://`, anyone on the network path can read those frames or inject control terms, so no level means what it says there.
- Proposed: `ws://` only from loopback, or from networks a node is told to trust, and `wss://` for every other peer.

**A key per peer, with the handshake unchanged.**
- Each side learns the other's name before it checks a MAC: C from A's challenge, A from C's reply. So the cookie `mac/4` takes can be looked up by that name.
- That ties the key to the claimed name. A relay still fails, as the MAC covers the URL dialled.
- A proposed `peers([peer(Pattern, Cookie, Level)])` option to `node_start/1` gives a peer, or a pattern of URLs, its key and level.
- `cookie(C)` stays, meaning every peer is trusted under one key.
- A pattern's key is identity for a group, not for a peer: anyone holding it can claim any name the pattern matches. Identity per peer needs an entry per peer.
- A refuses a name it has no key for exactly as it refuses a bad MAC. Otherwise a prober would learn which peers are configured, much as A today checks its own names only after the MAC.

**`trusted`** is what every peer gets today: any send, link, exit, kill and spawn.

**`restricted`** limits what a peer may do:
- It may send to, call, monitor and `actor_whereis/2` only registered names on an allow list.
- It may spawn only entry points declared for it. `link(true)` and `monitor(Ref)` are allowed on such a spawn, as they join only the actor it spawned.
- It may not start a link, or send exit or kill. Links this node started still get `link_exit`, which `'$actor_link_exit'/3` applies only to a link that exists.
- It may not ship code (3); that is the sandboxed level's.
- It has limits of its own: a proposed `max_spawns(N)` for its live spawns and a rate for its sends, as it could otherwise flood the node. `max_message_size` already bounds one message.

**Refusals.**
- A refused spawn or `whereis` answers `permission_error` through the error answers that exist.
- A refused send is dropped, as `deliver/3` drops a send to a name that isn't registered.

**Names, not Pids.**
- Pids are integers inside `Id@Node`, so a peer can guess them. An allow list of names is the boundary that holds.
- The cost: a restricted peer given a Pid in a reply can't send to it.
- If that's needed, each connection could keep the Pids this node has sent the peer, as capabilities. That means walking every outgoing message.

**`sandboxed`, built later.**
- It is a restricted peer that may also spawn any goal `safe_goal/1` (`library(sandbox)`) passes, and ship code (3).
- The check is conservative, so declared entry points come first.
- Designed on 2026-12-18 and built by 2026-12-19 in *The sandboxed level*, below, which found the check the small part of it.

### 2. Discovery: process groups

**Built** 2026-12-14, tested by `tests/misc/nodes_groups.sh` and, for a restricted peer, `tests/misc/nodes_trust.sh`. What the build settled:

- The predicates are `pg_join/2,3`, `pg_leave/2`, `pg_members/2` and `pg_groups/1`, exported by `library(actors/webnodes)`. `pg_members/2` gives `Pid-Card` pairs, this node's and its peers', in standard order. A group is any ground term, and `pg_join/2` gives the card `[]`. Only an actor of this node may join, and one elsewhere raises `domain_error(local_actor, P)`.
- `'$pg'` is a thread actor that `node_start/1` starts, so it runs whatever the caller's thread is doing. It stays across `node_stop/0`, and drops a message it can't take, such as a join for another node's actor, rather than end (the review after the build). Before any `node_start/1`, the `pg_*` predicates raise `existence_error(actor, '$pg')`.
- The nodeup notices are `monitor_nodes(true|false)`, named for Erlang's `net_kernel:monitor_nodes/1`. A subscriber gets `nodeup(Name)` and `nodedown(Name)` for every connection, by the peer's own name. A duplicate swapped for another gives neither.
- On nodeup, `'$pg'` sends the peer all its members at once, and only if it has any, so nodes that use no groups exchange nothing. Members go to trusted peers, and to restricted peers whose list names `'$pg'`. A seed answers its node list to trusted peers only.
- `seeds(URLs)` is tried up to five times, a second apart, as seeds often start together. A seed not reached by then is left, and `node_connect/1` can reach it later.

The proposal:

**Erlang's `pg` model, not `global`.**
- `global` keeps names consistent across the cluster with locks.
- `pg` keeps groups that are eventually consistent, which suits agents found by role ("planner", "checker").

**A group actor on each node.** It would be registered as `'$pg'`, with these predicates (all proposed):
- `pg_join(Group, Pid, Card)`;
- `pg_leave(Group, Pid)`;
- `pg_members(Group, Members)`.

**How members are kept.**
- Each node keeps its own members and monitors them. It tells the group actor on every connected node of each join and leave, over ordinary sends.
- A node's members are dropped when it goes down.
- An ordinary send doesn't say which node it came from, so the reader hands `'$pg'` the connection's name with each message. A join is kept only for Pids of that node, as `peer_pid/3` checks a control term's sender.
- A restricted peer reaches `'$pg'` only if its allow list names it.

**One addition to `library(actors/webnodes)`: nodeup notices.**
- `node_monitor/1` reports only `nodedown` today.
- A subscriber told `nodeup(Node)`, as by Erlang's `net_kernel:monitor_nodes/1`, lets the group actors swap their members when a connection comes up.

**Seeds and a full mesh.**
- A proposed `seeds(URLs)` option to `node_start/1` dials them at start.
- On connecting to a seed, a node asks the seed's `'$pg'` for its `nodes/1` and dials each one. So the cluster is a full mesh, as Erlang's is.
- Without that, two nodes that dial only the seed never learn of each other's members, since a node tells others only of its own.
- Sends already dial on demand (`remote_send/2` calls `connect/2`), so the mesh costs connections, not code. It suits tens of nodes, not thousands.

**The Card.** It holds a description and an input schema as a Prolog term. The A2A bridge (4) publishes the same Card as an Agent Card.

### 3. Code on other nodes: sent once, by hash

**Built** 2026-12-14 for trusted peers, and on 2026-12-19 for sandboxed ones (*The sandboxed level*, step 6), tested by `tests/misc/nodes_code.sh` and, for the dialect, `tests/misc/nodes_handshake.pl`. What the build settled:

- `node_code(Module)` is a directive in Module's own file, after `use_module(library(actors/webnodes))`. It reads and hashes the file as it loads, and raises if the file doesn't declare Module. The hash is SHA-1 in hex, which every build has: it names a version among trusted peers, so it needn't resist collisions made on purpose.
- `code(Modules)`, a module or a list, goes in a remote spawn's options. Each module they load that isn't a library goes too, dependencies first. A dependency must be `node_code/1`'s and loaded by its module's name (`use_module(helper)`), as the far node finds a module already loaded only by its name. Anything else raises `existence_error(node_code, Spec)` before anything is sent. Modules that load each other raise `domain_error(acyclic_node_code, M)`, as each would have to load first on the far node.
- The spawn carries `code([M-Hash, ...])`. A node lacking some answers `need_code(Missing)`, and the caller sends their texts in one `code(Ref, From, Texts)`, answered by `code_reply(Ref, R)`, and spawns again. Text goes as one quoted atom, as `~k` writes a string as a list about eight times its size.
- A goal that isn't qualified, or is qualified by user, and that a module sent exports, is sent qualified by that module, as the far node imports a module it is sent nowhere.
- The far node loads on thread `'$node'`, or a sandboxed peer's on its sandbox's thread, so a load and the spawns after it go in order. Before loading it checks the hash, that the first term declares the module, and that every term reads with the operators the text declares, exports and imports. This takes the place of dropping a module after a failed load: tpl can neither drop a module loaded from text nor load it again.
- A node holds one version of a module till it restarts. Another version, or a module of its own that isn't `node_code/1`'s, raises `permission_error(modify, module, M)`, and one whose text failed as it loaded raises that failure again. A text from a peer may be sent on.
- A restricted peer's spawn with code is refused as any option it may not give is, before any text goes, and a `code` term from it is answered `permission_error(load, code, M)`.
- Both dialects are offered, and the first the dialling node offers is agreed: tpl-node.2 between two nodes of this build. A peer that speaks only tpl-node.1 can't take code, and the spawn raises `existence_error(dialect('tpl-node.2'), Node)`.

The proposal:

**What can be shipped.**
- A proposed `node_code(Module)` marks a module as one that may be shipped.
- It reads and hashes the module's text when the module loads, so what's sent is what's running. A file read again later may differ.

**The spawn names its code.**
- A proposed `code(Module)` option to a remote spawn carries that hash.
- A far node without it answers the spawn with `need_code(Missing)`, listing every module the spawn needs and the node lacks, each with its hash. That covers the module's dependencies that aren't libraries.
- The caller sends their text once and spawns again, so code doesn't travel with every spawn.

**How it is loaded.**
- From a trusted peer, the text is consulted into the module.
- From a sandboxed peer, it goes through `safe_load/2` (`library(sandbox)`), which refuses unsafe clauses and directives, once its module is made from the text's checked first term (*The sandboxed level*). That is Web Prolog's `src_text` approach with the sandbox it needs.
- From a restricted peer it is refused (1).
- A hash counts as present only once its whole text has loaded. On a refusal or an error the module is dropped, as `safe_load/2` leaves what it loaded before a refusal. As built, the module is kept broken instead and refused till the node restarts (*The sandboxed level*, Sent code).

**One version per module.**
- A node holds one version of a module. Text with a different hash is refused until that module is unloaded or the node restarts, so one sender's version can't overwrite another's while it's in use.
- Naming each version's module by its hash was considered and dropped: it breaks code that names its own module (`M:G`, `use_module/1` of a sibling).
- Old versions are never unloaded on their own, so this keeps at most one per module.

**The wire change.** Sending the text and answering it are a new pair of control terms. So this is `tpl-node.2`, with `tpl-node.1` still offered (Co-existing with Web Prolog).

### 4. Bridges: gateways at the edge, MCP first

**Built** 2026-12-14 for MCP, tested by `tests/misc/mcp_stdio.sh` and `tests/misc/mcp_http.sh`. A2A followed from 2026-12-15 as `library(a2a)`, designed in `docs/a2a-bridge.md`: both sides, both bindings, streams, push notifications, signed and extended cards, and gateways from groups, passing the A2A TCK.

**Moved to branch `a2a`** on 2026-12-18, with its tests and `docs/a2a-bridge.md`, so `nodes` merges without it. At 4,100 lines it was larger than the nodes layer, its push notifications make requests to URLs clients give, and A2A changed three times in a year (0.2, 0.3, 1.0), against little sign that anyone wants Prolog agents behind it; MCP, where hosts are, covers a model using Prolog, and `library(llm)` Prolog using a model. Nothing else needed it. Options weighed:
- Option, taken: keep it whole on a branch of its own, to merge if A2A is asked for.
- Option: cut it to a core, the card and JSON-RPC `SendMessage`, `GetTask` and `CancelTask`, under 1,000 lines; still upkeep while no one uses it.
- Option: keep it on `nodes` as built.

**Merged into main** whole on 2026-12-21, on request, after a review fixed an unbounded `ListTasks` page token and the groups test's shutdown race.

What the MCP build settled:

- It is `library(mcp)`, with one predicate, `mcp_serve(Transport, Tools, Options)`. Tools is the list `llm_agent/4` takes, each `tool(Name, Description, Schema, Goal)`, so one list serves both, instead of the proposed `mcp_tool/4` declarations. A gateway serves only the tools it is given.
- A call runs as it does in `llm_agent/4`, by the same code in library(llm): arguments checked against the schema, `call(Goal, Args, Result)` in user unless qualified. A Result that is a JSON object also goes back as `structuredContent`.
- Arguments that don't fit the schema, a tool that fails, one that raises an error and one whose result is neither text nor JSON give a result marked `isError`, as the 2025-11-25 revision of MCP asks, so the model can correct itself. An unknown tool is a protocol error (-32602). Any other ball ends the server.
- Protocol versions 2025-11-25, 2025-06-18, 2025-03-26 and 2024-11-05 are answered. A client asking for another gets the newest.
- Over stdio, `user_output` is stderr only while the server runs, and is restored when the host closes stdin.
- Over HTTP it answers each POST with JSON, without SSE streams, which the protocol allows. Each POST is read and answered on a thread of its own with `http_spawn/2`, since 2026-12-17, so a slow tool holds up no other request; `max_spawned(N)` bounds them. A notification gets 202, and other methods 405. A request whose Origin isn't loopback or listed in `origins/1` gets 403. An `MCP-Protocol-Version` header not answered here gets 400. Without `token/1` the server binds 127.0.0.1. With it, it binds every address and wants `Authorization: Bearer Token`.

The proposal:

**A gateway is a trust boundary.**
- Its clients get whatever its tools do, on trusted nodes.
- Over HTTP it listens on localhost unless it is given a token for clients to present (proposed).
- Its tools are declared as a restricted peer's entry points are (1).

**MCP.**
- Tools are declared with a proposed `mcp_tool(Name, Description, InputSchema, Goal)`.
- They are served over stdio, where the host starts `tpl`, or over HTTP through `http_server/2`.
- Over stdio, stdout carries the protocol, so `user_output` goes to stderr: an actor writing to it would otherwise corrupt the stream.
- A tool whose Goal is `actor_call/3` to `Name@Node` lets one MCP endpoint front the whole cluster.

**A2A, after MCP** (built, kept on branch `a2a` for a while, and merged, as above).
- A task's id names the actor running it. `message/send` starts or continues it, `tasks/get` reads its state, and cancelling it is `actor_exit/2`.
- One `actor_call/3` per task would block for as long as the task runs.
- The group Cards (2) are published as Agent Cards. Built: a gateway that sends each task to one member of a group, `group(Group)` and `a2a_forward/2,4`, with a fixed card; and `group(Group)` among a model's tools, each distinct member card a tool and a skill of a live card. See *Gateways from groups* in `docs/a2a-bridge.md`.

**Outside the node wire.**
- Both are gateways, so `tpl-node` stays Prolog terms and Web Prolog's door stays open.
- Both are JSON-RPC over HTTP, and MCP also runs over stdio, on `library(http)` and `library(json)`.

### 5. A tool-calling loop in library(llm)

**Built** 2026-12-14, tested against a scripted server by `tests/misc/llm_tools.pl`. What the build settled:

- A reply with tool calls is `tool_calls([call(Id, Name, Args), ...])`, so `assistant-Reply` is always a valid message. A tool's result goes back as `tool(Id)-Content`.
- Goals run in `user` unless qualified, or unless Tools is given as `M:Tools`. The caller's module can't be taken, as Trealla qualifies meta-arguments only when a clause is read, and never a list.
- The schema subset checked is `type` (with a list of types), `enum`, `required`, `properties` and `items`, nested. An integral float such as `3.0` counts as an integer, as in JSON Schema.
- Only `error(_, _)` from a tool goes back to the model. Any other ball, such as a time limit, passes through `llm_agent/4`. A Result that is neither text nor JSON is the program's mistake and raises `type_error(tool_result, R)`.
- `max_steps(N)` defaults to 10 and raises `llm_error(max_steps, N)` when reached. A `messages(-All)` option gives the whole conversation, for an agent that keeps it.
- Building it found that `call(M:G, A...)` in a clause body lost its extra arguments when `G` was unbound at compile time, and with `M1:M2:G`. Both are fixed.
- To check: llama-server 0.9 takes tool calls by default (`--jinja` is on), and vLLM needs `--enable-auto-tool-choice` with a `--tool-call-parser`. Ollama, LM Studio and hosted services take them by their documentation. No live model was run here: none is installed.

The proposal:

**A `tools(Tools)` option to `llm_chat/3`.**
- Each tool is `tool(Name, Description, Schema, Goal)`.
- The reply is text, or the calls the model asked for.

**How a tool runs.**
- Goal is called as `call(Goal, Args, Result)`: Args is the model's arguments as a `json_chars//1` term, and Result is text or JSON for the model.
- A server needn't hold the model to Schema, so Args are checked first, for the schema's required properties and their types (a subset of JSON Schema). A mismatch goes back to the model as an error, as a tool's own error does.

**A proposed `llm_agent(Messages, Tools, Reply, Options)` loops:**
- run each call;
- add its result as a `tool` message, a role `llm_chat/3` already takes;
- ask again, until a text reply or `max_steps(N)`.
- Several calls in one reply run one at a time, in order. Running them at once can come later, for tools that are `actor_call/3`.

**The model never writes a goal.** It picks a tool name and gives JSON arguments, and each name maps to a fixed Goal.

**A tool's Goal can be `actor_call/3` to another agent**, which is where the pieces meet.

**To check:** that each server `library(llm)` names takes the `tools` field.

**It doesn't need nodes**, so it can go to main on its own.

## The sandboxed level

Designed on 2026-12-18, and built on 2026-12-18 and 19 as its order of work (below) records. Closing the gaps, 1 sketched a third level for `peers(...)`: a restricted peer that may also spawn any goal `safe_goal/1` (`library(sandbox)`) passes, and send code (3). Checked against the code, the check is the small part. The rest is what a goal that passed may do as it runs: reach other actors, spend time and memory, and load code.

### What was found

Probed on 2026-12-18 on `nodes` at de1d50cd, and on main where it says so.

- **No actor predicate passes `safe_goal/1`.** `actor_send/2`, `actor_recv/1`, `actor_self/1`, `actor_spawn/2` and `actor_call/3` are all refused, as the check follows them into `task_send/2` and `task_self/1`. A sandboxed goal couldn't take a message.
- **Declaring them safe isn't enough.** Whether `actor_send(P, M)` may go depends on what `P` is when it runs, which the check doesn't see.
- **A goal run in `user` reaches the node's own code.** With `wipe_accounts :- retractall(account(_))` in `user`, `safe_goal(user:wipe_accounts)` passes, as its body is safe, and `retract/1` of a fact passes in the goal's own module. In a module of its own, the check refuses a call to a `user` predicate with `existence_error`, though at run time the call would fall through to `user`.
- **`safe_load/2` refuses a sent text as written.** Its first term, `:- module(M, Es)`, and `:- use_module(helper)` of a sibling each raise `permission_error(execute, sandboxed_directive, _)`. `use_module(library(...))` loads, `library(actors/webnodes)` included.
- **`call_with_time_limit/2` lands in the wrong task**, on main too. An alarm is kept per thread, so it is raised in whichever task or query runs when it expires. An actor waiting in `actor_recv/1` under a 0.2 s limit never timed out, and another, spinning with no limit, got `time_limit_exceeded` at 0.2 s. With no other actor, the main query's own receive got it. Thread actors keep their own. It passes `safe_goal/1`, so a sandboxed actor could throw it into any task of its thread. Fixed on main the same day (*Fixed on main*, below).
- **`call_with_inference_limit/3` works per task.** It stopped `loop :- loop` in 34 ms. An actor waiting under a limit of 50,000 spent none of it while another ran 200,000 turns of a counting loop. A limit set inside it can't outlast it: under an outer 100,000, a loop of inner limits of 10^9 got one `inference_limit_exceeded` from the inner call, and the outer one then ended it, in 4 ms.
- **Neither limit stops a goal that catches everything.** Under each, `repeat, catch(loop, _, true), fail` ran till the probe's 5 s timeout, as each limit is an ordinary exception. A kill can't be caught: with `task_time_slice` at 10, `actor_exit(A, kill)` ended such a loop at once, given a builtin in it for the slice to stop at (next point).
- **Tasks share their thread's time only when sliced.** With `task_time_slice` at 0, the default, an actor spinning for 0.5 s held another off for 500 ms; at 10, for 13 ms. A slice is taken only at a builtin, though, so `loop :- loop`, which calls none, kept its thread even at 10, on main too. Nothing on the thread ran again, so nothing there could kill it. Fixed on main the same day (*Fixed on main*, below).
- **Memory isn't counted.** `length(L, 2000000)` ran within a limit of 100 inferences.
- **Remote spawns share one thread.** Task actors from other nodes run on `'$node'` (Remote spawn), so one that never yields holds up every later spawn, from every peer.

### The design

**The level.** `sandboxed(Opts)` takes `restricted(Opts)`'s options, with the same defaults, and:
- `budget(N)`, the inferences an actor may run on each message it takes, 10,000,000 by default (decision 2);
- `memory(Bytes)`, the memory an actor may hold, 64 MB by default (decision 5);
- `modules(Names)`, the modules the peer may send, none by default (decision 4).

Whatever a restricted peer may do, a sandboxed one may, and a term it may not send is answered or dropped as a restricted peer's is. Its plain `ws://` rule is the same.

**Spawns.**
- A declared entry point spawns as for a restricted peer: in `user`, unchecked, as the node's own code.
- Any other goal must pass `safe_goal/1` qualified by the sandbox's module, and runs there. A refusal raises the check's error at the caller, such as `permission_error(call, sandboxed, G)`.
- The spawn options and `max_spawns` are a restricted peer's.

**A module per sandbox.**
- Each `peer(Pattern, Key, sandboxed(Opts))` entry gets a module, named by its place in the list (`'$sandbox_1'` and so on), made at its first spawn.
- So `assert/1` and `retract/1` act only on that module, and the check refuses calls into `user`. A flag in C makes the module's database builtins see its own predicates only, as otherwise they fall back to `user`'s (Order of work, 3). Code the owner wants a sandbox to reach goes in an entry point or a library. The check refuses a call into any other module, and into a library that keeps state in dynamic predicates, as `library(actors/webnodes)` does (Order of work, 7).
- One per entry, not per peer name: a pattern can match any number of names, a module can't be dropped, and a pattern's key is shared by its group anyway (Closing the gaps, 1). The peers of one entry share its facts.

**The actors of a sandbox.**
- Each actor a sandboxed peer spawns carries its sandbox's tag, set in C as the task is made, and so does each actor that one spawns. No code of its can drop the tag.
- `library(actors/webnodes)` declares the actor predicates safe with `sandbox:safe_primitive/1` clauses, and each checks its target as it runs when the caller has a tag (decision 1):
  - by Pid, only actors of its own sandbox. The test is in C, in `task_send/2` and the exit and kill paths: two tags compared, so an actor with none pays one test;
  - by name, only the names on the entry's `names(...)` list, and only to send, call or monitor, as for a restricted peer;
  - on another node, only a connected peer of its own entry. A send through this node to a third would carry this node's trust there.
- `actor_spawn/2,3` makes local task actors only, under the peer's `max_spawns`, with no options but `link(true)`, `monitor(Ref)` and `trap_exit(true)`: no `node(N)`, `name(N)` or `thread(true)`.
- Allowed, to a target it may reach: `actor_send/2`, `actor_call/3,4`, `actor_reply/2`, `actor_send_after/4`, `actor_link/1`, `actor_monitor/2`, their undoing, and `actor_exit/2`. Allowed on itself: `actor_self/1`, `actor_recv/1,2` and `actor_cancel_timer/1`, which cancels only its own sandbox's timers.
- Refused, as the check passes none of them: `actor_register/2`, `actor_unregister/1`, `actor_whereis/2`, `actor_alive/1`, `actor_property/2`, `actor_flag/2`, the supervisor predicates, and the `node_*` and `pg_*` predicates. The check refuses the `task_*` and `thread_*` ones already.
- A refusal raises `permission_error(access, actor, P)`, the form a refused `whereis` answers now; a spawn's, `permission_error(spawn, option, O)` or `resource_error(max_spawns)`.
- So, as for a restricted peer, a call from one of this node's own actors can't be answered: the reply goes by Pid to an actor with no tag.
- `gen_server`, `gen_statem` and supervisors are left out of a first version. Each passes the check only if all it reaches does, and keeps facts of its own, so they would be tried one by one.

**Sent code.**
- A sandboxed peer's texts load through `safe_load/2`, after the checks every text gets now: the hash, the module declaration and each term read.
- `library(actors/webnodes)` makes the module and its exports from the checked first term, and gives `safe_load/2` the rest, as it refuses `:- module/2`.
- A `sandbox:safe_directive/1` clause takes `:- node_code(M)` for the text's own module, and `:- use_module(Sibling)` for a module the same sandbox sent that has loaded.
- A text's directives run none of its goals: declarations, `op/3`, flags, libraries, `node_code/1` and siblings only. A goal directive or `initialization/1` is refused, as it would run on the sandbox's thread outside its tag and limits (Order of work, 6). An actor does its own setting up.
- The module is flagged as a sandbox's, as `'$sandbox_I'` is, so its `retract/1`, `clause/2` and the rest see its own predicates only.
- Only the names on `modules(Names)` may be sent (decision 4). `node_start/1` refuses a name on two entries' lists: a sent module keeps its facts in itself, so two sandboxes would share them.
- A text refused part way leaves its module broken, as a failed load does now, and a later spawn that needs it gets the error again.
- A module the node holds already, from a trusted peer or its own, is used as it is: `safe_goal/1` checks a spawn's goal through that module's clauses, wherever they came from.

**Time.**
- Each actor of a sandbox runs under an inference budget kept in C, as `call_with_inference_limit/3`'s is, and checked at every goal, but in a field of its own, so the goal's own `call_with_inference_limit/3` can't lift it. Taking a message renews it, so a long-lived agent is bounded per request (decision 2). When it runs out the actor is ended, so no `catch/3` or cleanup keeps it going (Order of work, 5). It ends with reason `inference_limit_exceeded`, the word `call_with_inference_limit/3` uses.
- Bigint arithmetic pays for its digit operations from the budget, about 32 to a goal, and stops part way once the budget is spent or a kill comes, so `X is 3^30000000` ends within its goal; `crypto_password_hash/2,3` pay for their iterations before they start. Any other builtin costs one goal whatever its arguments: sorting a 500,000-element list, which a 64 MB limit allows, takes about 25 ms for one inference, so a loop of such calls runs far longer than its budget suggests. The budget bounds goals, as `call_with_inference_limit/3`'s does; a CPU-time limit per message would bound the rest (open).
- A sandbox's actors run on a thread of their own, made at its first spawn, not on `'$node'`, so one that never yields holds up only its own sandbox (decision 3). Within a sandbox it holds up its siblings till its budget runs out. Slicing only the sandboxes' threads would end that, but `task_time_slice` is one flag for the process, so it needs a slice per thread in C: a later step, if wanted.

**Memory.** Each actor of a sandbox runs under `memory(Bytes)` (decision 5):
- It is the limit a thread takes from `thread_create/3`'s `stack_limit(Bytes)`, set on the actor's task, as each task is a query of its own, and an account of its own in the allocator: what the actor allocates as it runs is charged to the account, and credited back when it is freed, whatever frees it. Its areas are measured as each takes a new page, and the account at each goal. One allocation of 4 KB or more that would take the account past twice the limit is refused, so no single builtin goes far past it.
- An actor over it is killed, as for the budget, with reason `resource_error(stack)`, the error the limit raises in a thread.
- It counts the actor's frames, choicepoints, trail, variable slots and heap, the solutions `findall/3` and its kind are collecting, and its strings, bigints, atoms, the facts it asserts and the messages it sends, till they are freed. What outlives the actor isn't counted after it ends: facts left in the sandbox's module, atoms, and messages in other actors' mailboxes. For those, sandboxed peers go to a node of their own, in a process with OS limits (`ulimit`, a container).
- A 32-bit build's allocator has no room for an account in a block's header, nor does a 64-bit one past 65,535 actors at once; there only its areas count, as before step 7's fixes.
- Checked on a thread on 2026-12-18: under 10 MB, `length(L, 2000000)` raised `resource_error(stack)`. `findall/3` of 3,000,000 didn't till step 5 (Order of work, 5).

**When its peer goes.** A sandbox's actors keep running after its peer's connection goes, as a restricted peer's do and as in Erlang, and still count under `max_spawns` (decision 6). One spawned with `link(true)` is told `noconnection` and, unless it traps exits, ends with it.

### Decisions

All six were taken on 2026-12-18. Each keeps its options, with what was decided first.

1. **Where the run-time checks go.**
   - Decided: the tag in C.
   - Option, proposed: a tag on the task in C, compared in `task_send/2` and the exit and kill paths, with the name and remote paths checked in Prolog.
   - Option: all in Prolog, in `actors.pl`, asking a builtin for the caller's tag on each send, which every actor pays, sandboxed or not.
   - Option: rewrite the sandboxed goal and sent code so actor calls go to checked copies. A closure built at run time and given to `call/N` would still reach the real ones.
2. **The budget.**
   - Decided: per actor, renewed at each message, 10,000,000 inferences by default. Here that is 0.3 s of `loop :- loop` and 2.3 s of naive reverse, so a rough bound on time, but one that ends a loop.
   - Option, proposed: per actor, renewed each time it takes a message, so a long-lived agent is bounded per request. `task_recv/2` would renew it.
   - Option: per actor over its whole life, which ends a long-lived agent sooner or later.
   - Option: per sandbox, a rate of inferences a second across its actors, a token bucket as `max_rate` is.
   - Spawning afresh doesn't escape any of them for long: `max_spawns` bounds the actors alive and `max_rate` the spawns a second.
3. **Fair time.**
   - Decided: a thread per sandbox, with no slicing for a first version. Slicing only the sandboxes' threads is a later step, if wanted.
   - Option, proposed: a thread per sandbox, so a sandbox can starve only itself, with no change to how other tasks share time. It costs a thread for each entry in use.
   - Option: turn `task_time_slice` on whenever a sandboxed peer is configured; since c6d27d7c a slice is taken in goals that call no builtin too. That changes how every task on the node shares its thread: a get and then a set between tasks, unprotected, can lose updates.
   - Option: both.
4. **Who may send which module.**
   - Decided: `modules(Names)` per entry, none by default, and a name on two entries' lists refused.
   - Option, proposed: `modules(Names)` per entry.
   - Option: any name not yet held, as for a trusted peer. A sandboxed peer could then take a name first and block a trusted peer's module of that name till the node restarts.
   - Option: names prefixed per sandbox. That breaks code that names its own module, as Closing the gaps, 3 found for a module per version.
5. **Memory.**
   - Decided: the last option below, found while deciding, with OS limits for what it doesn't count; `memory(Bytes)`, 64 MB by default.
   - Option, proposed for a first version: nothing in tpl. Sandboxed peers go to a node of their own, in a process with OS limits (`ulimit`, a container), so running out ends only that process.
   - Option: a count of cells per task in C, checked where a heap grows, killing the task at a limit. New work, its cost unknown.
   - Option: a thread's existing `stack_limit(Bytes)`, set on each sandboxed task, as each task is a query with that field. A few lines of C, checked only when an area takes a new page; it counts what the actor holds, not asserted facts, mailboxes or atoms.
6. **When the peer goes.** A sandboxed peer's actors keep running after its connection goes, as a restricted peer's do, and still count under `max_spawns`.
   - Decided: keep them. A `grace(Secs)` option, ending them after that long with no peer of the entry connected, can come later if orphans prove a problem.
   - Option: keep that, as in Erlang, where links and monitors tell those who care.
   - Option: end a sandbox's actors with `noconnection` once no peer of its entry is connected, as nothing else answers for them.

### Fixed on main

Each was a bug for any program with task actors, sandbox or not. The first two were fixed on main on 2026-12-18 and merged into `nodes` as a46be4e4; the third, found in step 5, on 2026-12-19, merged as feb03a96; the fourth, found by the race check after step 6, the same day, merged as b0cca00d:

- b93a2b8c: `call_with_time_limit/2` in a task actor is raised in the task that set it, not in whichever task runs when it is due. Tested by `tests/sundry/task_time_limit.pl`.
- c6d27d7c: a sliced task is preempted at a user goal too, so a loop that calls no builtin gives way, as decision 3's second option needs. Tested by `tests/sundry/task_time_slice.pl` and `tests/misc/task_slice_fuzz.pl`.
- f54d3d07: a task actor's kill passes `catch/3` by, as a thread actor's does, so a recovery that loops can't keep it going; and a cancel from another thread is taken at the task's next goal, so a task that never yields can be killed, sliced or not. Tested by `tests/sundry/actor_kill_uncaught.pl` and `tests/sundry/task_cancel_unsliced.pl`.
- 06f91e09: a task actor is made off the run queue and put on it by `'$task_release'/1` once `actor_spawn/3` has its name, link or monitor in, so a spawner that waits for `'$actor_links'` held by another thread can't let the child run, and end, first: that raised `existence_error(actor, P)` for a child that had run, losing its exit reason, or left a name on a dead actor. With it, `mutex_lock/1` in a query under a task, a callback's or a portray goal's, took a contended mutex without holding it; it waits now, or is refused one a sibling task holds, as a thread's own query is. Tested by `tests/sundry/actor_spawn_contended.pl` and `tests/sundry/task_mutex_subquery.pl`.

These were bugs for any program, found while building nodes. d57a9976 was merged into `nodes` as 2eacf8be in step 7; the other three, found by the second review on 2026-12-19, as e55a274a:

- d57a9976: `library(sandbox)` checks a goal's meta-called goals on one copy each, so a large goal costs linear time, where a 40 KB goal cost 1 GB, and `safe_load/2` loads its text with no expansion hooks or `table/1`. Tested by `tests/sundry/sandbox_check_deep.pl`, `tests/misc/sandbox_check_deep.pl` and `tests/sundry/sandbox_load.pl`.
- 9342b8c5: `error(String, _)` is an ordinary error to `catch/3`. A string formal with the text `$abort` or `unwind` was taken for the system's own abort, which no `catch/3` takes, so a peer's answer could end the caller. Tested by `tests/issues/test1152.pl`.
- 0a4a7849: a second `thread_join/2` on one thread raises `permission_error(join, thread, T)`, as in SWI, and halt leaves a thread being joined to its joiner. Halt joined it again, which ASan aborts on, once the HTTP server's acceptor was a thread. Tested by `tests/sundry/thread_join_twice.pl`.
- 4e3e0591: with threads, `http_server/2` reads each connection's TLS handshake and request head on a thread of its own, within its timeout as a whole, so a quiet client holds up no other; requests are still served in turn on the server's thread. At most 16 connections from one address, and 256 in all, wait at once. Four quiet connections had kept a node's dial waiting 10 s. Tested by `tests/misc/http_server_timeout.pl`.

### Order of work

1. On main, the time limit fix. Done (b93a2b8c).
2. The tag in C, with a sundry test: sends, exits and kills by Pid across tags refused, the tag passed to children, and skynet unchanged. Built on 2026-12-18:
   - `unsigned sandbox` on the query. `'$task_sandbox'(?Tag)` reads it, or sets it once: a task can't leave its sandbox or join another. Webnodes calls it as a sandboxed spawn's first goal (`in_sandbox/4`), before any of the peer's code runs. Every task, subquery and engine a tagged task makes takes its tag as it is made.
   - `task_send/2`, the send-after timer and `task_cancel/1` refuse a tagged task's act on a task of another tag with `permission_error(access, actor, Pid)`. `actor_exit/2` asks `'$task_may_reach'/1` first, as its kill of a thread actor goes by `thread_cancel/1`. An untagged task pays one test.
   - Found in building: a death path sends exits, kills and `down`s to linked and watching actors of any tag, the node's own among them. So a task past `'$task_actor_down'` isn't checked; by then only library code runs in it.
   - Found in building, for step 4: a timer to a name marks itself down before it sends, so it skips the check. Sends by name get their check in Prolog there, which `actor_send_after/4` needs too.
   - `tests/sundry/task_sandbox.pl`: 22 checks, all three faults (no check, no death-path exemption, no inheritance) caught. skynet with a million actors on one thread: 101.43 and 101.45 billion instructions before and after, 0.02%. `make test`, `make misc` and the actor tests under ASan pass.
3. The level, the module per entry and the spawn check, in `nodes_trust.sh`: a safe goal spawned, an unsafe one refused, a `user` predicate out of reach, and an asserted fact landing in the sandbox's module. Built on 2026-12-18:
   - `sandboxed(Opts)` takes a restricted peer's options and `budget(N)`, `memory(Bytes)` and `modules(Names)`, checked and kept for steps 5 and 6. `library(sandbox)` loads with the first sandboxed entry, as it adds 10 ms to a start.
   - The module is `'$sandbox_I'` for the I-th entry of `peers(...)`, made at its first spawn, and the tag is I. `node_stop/0` doesn't drop a module, so a node started again in the same process with its entries in another order would give one sandbox another's facts.
   - The check runs in the connection's reader, as a restricted peer's does, and gives the term to act on (`allowed/4`). An allowed spawn goes to `'$node'` as `in_sandbox(Tag, G)`, which sets the tag before G runs: an entry point as `user:Goal`, any other goal as `'$sandbox_I':Goal`. The check runs on a copy of the goal.
   - Found in building: in a module without a predicate of its own, `retract/1`, `retractall/1`, `clause/2` and `abolish/1` fell back to `user`'s. A sandboxed `retractall(ledger(_))` emptied the node's own `ledger/1`, and `clause/2` read it, and `safe_goal/1` passes both, as acting on the goal's own module. In SWI, `retract/1` and `retractall/1` act on the module's own predicate only, but `clause/2` reads `user`'s too.
   - Decided: a flag in C, set by `'$sandbox_module'/1` (`/2` since step 7, which gives the flag the sandbox's tag), so the database builtins in a sandbox's module see its own predicates only (`search_db_predicate()`, and `find_db_predicate()` ignoring a match cached on the term). A call there still falls back at run time, but the check refuses one to a predicate the module lacks. `current_predicate/1` and `predicate_property/2` don't see `user`'s from there either. SWI's rule for `retract/1` on main is a separate question, on the to-do list.
   - `nodes_trust.sh` has a fourth node, D, on port 3469, sandboxing A. A safe goal runs, and its fact is in the sandbox and not in `user`; D's `ledger/1` is neither read by `clause/2` nor emptied by `retractall/1`; a fact of the same name goes in the sandbox only; `halt`, `wipe` and `user:wipe` are refused; and an entry point runs under tag 1. It caught five faults: the module unflagged, `find_db_predicate()` without its sandbox test, no `safe_goal/1`, the goal run outside the module, and no tag. `make test`, `make misc`, and `make test` under ASan pass.
4. The actor clauses and their run-time checks, by Pid, name and node. Built on 2026-12-18:
   - `'$actor_may'/3` in `actors.pl` checks a tagged caller's target before `actor_send/2` by name or node, `actor_call/3,4`, `actor_send_after/4`, `actor_link/1`, `actor_monitor/2` and `actor_exit/2`. `actor_send_after/4` is checked when it is set, as its timer to a name skips the check when it fires (step 2). `'$task_sandboxed'/1` gives the caller's tag, and fails for none and on a death path, as the C check does.
   - The check asks `library(actors/webnodes)`, through `'$actor_remote'(sandbox(Q))`, whether a name is on the entry's list and whether a node is a connected peer of the entry. So `library(actors)` holds no list of its own, and with no node every name and node is refused.
   - A send by name that passes goes by `'$task_send_named'/2`, which skips the C check by Pid, as the name's holder isn't in the sandbox. A call's own send and monitor go the same way once the call has passed.
   - Found in building: a timer's Ref is a number, so `'$task_cancel_timer'/1` let a sandbox cancel the node's own timers. A timer now keeps its setter's tag, and a tagged task's cancel of another's fails, as for one that has fired.
   - A sandboxed `actor_spawn/2,3` counts under its peer's `max_spawns`, the peer found through `spawned_by/2`, which now records each sandboxed actor's children too, so the peer may reach them by Pid as it may the actors it spawned. A place is held under a Ref while the actor is made and given back if making it fails. With no node running, as in `task_sandbox.pl`, nothing is counted.
   - The sandbox's module imports `library(actors)`. Its predicates are passed by `sandbox:safe_primitive/1` and `safe_meta_predicate/1` clauses that hold only while webnodes checks a sandboxed spawn, so another use of `library(sandbox)` in the same process isn't widened.
   - Cost: the sandbox's test as a first branch of `actor_spawn/3` cost a spawn about 600 instructions, as any if-then-else branch costs as much, and skynet with a million actors on one thread 0.67% (101.76 to 102.50 billion instructions). So, on request, `'$actor_spawn_route'/2` in C now says in one call whether a spawn is a sandbox's, needs its options read (`node/1`, `thread/1` or a variable in them) or makes a plain task actor, and `actor_spawn/3` goes by it with a clause for each. That also skips the two branches a plain spawn failed through before: skynet runs 98.97 billion, 2.7% under the code before step 4 (means of five runs each). A send by Pid pays nothing more; a send by name and a link, monitor or call pay one branch.
   - `nodes_trust.sh` adds 16 checks, `task_sandbox.pl` 6 (28 in all). They caught eight faults, and the route's two (no `sandboxed`, no `options`): no check in Prolog, a name allowing link and exit, a send by name checked in C, any node taken as a peer, the declarations held always, any timer cancelled, no sandboxed spawn path, and the module without `library(actors)`. `make test`, `make misc`, and `make test` and `nodes_trust.sh` under ASan pass.
5. The budget, the memory limit and the thread per sandbox: `loop :- loop`, the catch-all loop and `length(L, 2000000)` all ended, and a trusted peer's spawns not held up meanwhile. Built on 2026-12-18:
   - `in_sandbox/4` calls `'$task_limits'(Budget, Memory)` after the tag, before the peer's code. The budget is a goal count of its own on the query, apart from `call_with_inference_limit/3`'s, and the memory is the `stack_limit` a thread takes. All a sandboxed actor makes takes both, a new actor or engine with its budget afresh. Taking a message renews the budget, in each of the three places a receive takes one.
   - Past either, the limit stays passed, and each goal throws `error('$abort'(sandbox_limit), sandbox)`, which `catch/3` passes by, as it does an abort caught once. A cleanup's or a recovery's goals are thrown at too, so neither keeps the actor going. Library code inside `sig_atomic/1` isn't, so it isn't left half done; a sandbox's or `user`'s goal is even there, as `setup_call_cleanup/3` runs its setup so.
   - The actor's own catcher (`'$actor_task_body'`) starts its handler with `'$task_death_path'`, and `'$call_cleanup'` stops the throws as it takes the ball when a handler starts so, before the handler's `call/1` is a goal to throw at. The death path then runs, and gives the limit's reason from `'$task_limit_out'/1`.
   - A sandbox's spawns go to a thread of their own, `'$node_sandbox_I'`, started by its first spawn as `'$node'` is; the spawner facts are kept by `node` or `sandbox(Tag)`.
   - Found in building: a task actor's kill was thrown once, as `unwind(abort)`, so `catch(loop, _, loop)` outlived `actor_exit(P, kill)`; and a task that never yielded couldn't be killed from another thread at all, as a cancel was taken up only when it yielded. A sandbox's limits didn't rely on either. Both fixed on main as f54d3d07 (*Fixed on main*).
   - Found in building: a thread's `stack_limit` didn't count the solutions `findall/3` and its kind collect, so `findall/3` of 3,000,000 passed a 10 MB limit in a thread, and one that never ends held the memory its budget allowed. They are counted now, for threads as well, and checked as the queue grows.
   - Found in building, open: as decided, any message renews the budget, so an actor that sends itself messages, or two of a sandbox that send each other theirs, renew it for ever. Each is still bounded per message, and holds up only its own sandbox's thread.
   - Found in building: a goal of builtins only, called unqualified from library code, runs in that library's module, so the rule above would spare it inside `sig_atomic/1`. Webnodes always runs a sandbox's goal qualified, by its module or `user`, so it is thrown at there.
   - Tests: D's entry in `tests/misc/nodes_trust.sh`, with 20,000,000 inferences and 10 MB, B and D trusting each other for the spawn held up or not; and `tests/sundry/task_limits.pl`, 17 checks, each actor on a thread. Nine faults of ten caught: no renewal, a throw once only, no death-path mark, `user`'s goals spared inside `sig_atomic/1`, no thread per sandbox, queues not counted, memory thrown as a catchable error, no limits set on a node, no limit reason. The tenth, checking a new page after counting what took it, changed no line, so it was left out. skynet with a million actors on one thread: 99.30 billion instructions, against 99.62 before.
6. Sent code through `safe_load/2`, and a module name on two entries' lists refused. Built on 2026-12-19:
   - A sandboxed peer's `code` term goes to its sandbox's thread, as its spawns do, and loads there by `safe_load/2` if its entry's `modules(Names)` has the module. A spawn with `code(Hashes)`, an option a sandboxed peer may now give, is answered `need_code(Missing)` before its goal is checked, so the check sees the modules loaded; a missing module not on the list is refused there, `permission_error(load, code, M)`, before any text is sent.
   - `sandboxed_load/5` makes the module, flags it with its sandbox's tag (`'$sandbox_module'/2`; `sandboxed_load/3` and `'$sandbox_module'/1` until step 7), declares its exports from the checked first term, makes the exported predicates dynamic, as `safe_load/2` asserts each clause, and gives it the rest of the text. The actor predicates are declared safe for the load, as for a spawn's check, so a body that sends passes.
   - Decided in building: a sandboxed text's directives run none of its goals. `safe_load/2` runs a goal directive and `initialization/1` by `safe_call/1`, which would be on the sandbox's spawning thread, untagged and with no budget: `:- repeat, fail.` would hold it for good, and a goal that builds a long list would meet no limit. Running them as an actor of the sandbox would need a load to answer from a tagged task, which can't send to the node's. So they are refused, `permission_error(execute, sandboxed_directive, (:- D))`, and an actor sets itself up as it starts.
   - Found in building: the check every text gets before it loads read a text's `use_module/1` targets into a scratch module, to learn their operators, before anything refused them, so a sandboxed text could have loaded any file the node can read. A sandboxed text's are checked first, a library by `safe_path/1` or a module of its list held here.
   - `node_start/1` refuses a module on two sandboxed entries' lists with `permission_error(share, module, M)`.
   - Tests: `tests/sundry/sandboxed_code.pl`, 21 checks through the loader with no network; and D in `tests/misc/nodes_trust.sh` takes `boxed` and `boxhelp` from A, runs them in its sandbox, their facts apart from D's and under its budget, and refuses `boxoff`, off its list, `boxbad`, whose clause calls `shell/1`, and `boxsets`, whose directive runs a goal. All ten faults tried were caught: a module on two lists, one off the list loaded, any directive passed, a `use_module/1` read before its check, the module unflagged, the actor predicates undeclared for the load, any export, no `need_code` before the goal's check, a sandboxed text loaded as a trusted peer's, and no hook for `node_code/1`.
   - Found on 2026-12-19, asked whether a spawn's answer can beat its record. A peer's own spawn can't: `node_spawn/7` runs on its thread's root, which no task interrupts, and records the actor before the actor's first act sends the answer. A sandboxed actor's spawn could. It made the child, then took the mutex to record it, and a task waits for a mutex held elsewhere by yielding, for 5 ms at least, so the child ran first: the peer's sends to it were dropped, its monitors answered `noproc`, and the child's own spawns refused under `max_spawns`. Another peer's traffic on the node was enough, 100 sends lost in 1000 over TCP. A `link(true)` yielded the same way, as would a time slice, if set; and the budget could run out between the place, the actor and its record, leaving a place held, or a child alive that nothing counted, at a budget the peer could aim for. Now the place, the actor and its record are one `sig_atomic/1` step, with the record put in before the lock; and since main's 06f91e09 (*Fixed on main*) a new task actor is off the run queue till its record and options are in.
   - Found with it. With time slices, a task stopped inside `locked/1` got its thread's root refused the mutex, so `node_spawn/7` lost its record; `locked/1` holds slices off its goal now. A reader's check of a spawn's `code(Hashes)` while the sandbox's thread loaded the module raised `permission_error(modify, module, M)`; a module still loading is lacking now, answered `need_code`, and a load is claimed and ended under the mutex. And a Ref a peer gave twice had one spawn give back both places, so up to twice `max_spawns` could live; a place given back is one place now. `tests/sundry/sandboxed_spawns.pl`, 6 checks with no network, caught 9 of the 10 faults tried; the tenth, the reader's check without the mutex, leaves a window too short to hit.
7. The README's *Nodes* section, this document, and a review round. Done on 2026-12-19:
   - Found by the review: the check let a sandboxed goal call any exported predicate of a module held here whose clauses pass it, and that predicate acts on its own module's facts. A node's exported `withdraw/1` took a balance from 100 to 90; another sandbox's sent module had its facts wiped; `webnodes:nodes/1` and `pg_members/2` read the node's peers and groups; and `http_dispatch:http_handler/3` would have added a handler to the node's server, run untagged. So the design's "only through an entry point" and decision 4's reason for refusing a module on two lists didn't hold. A goal built as a sent module's code runs, checked then by `safe_call/1`, did the same.
   - Fixed: `library(sandbox)` takes a hook of its own, `refused_module/1`, asked where its walk enters a module: a goal's root, a qualified call, an imported fact, and an imported predicate's clauses. With no clauses for it, as for any other user of the library, nothing changes. `library(actors/webnodes)` refuses every module but the sandbox's own, those on its entry's `modules(Names)`, `system`, and a library that keeps no dynamic predicate: `'$stateless_library'/1`, a module declared while library code loads, with none but the expansion hooks and `'$directive'/1` every module is made with. As a sandbox's goal or text is checked, the module and list come from the check; in a running actor, from its tag, recorded by `node_start/1` and kept past `node_stop/0`, and with no record, the sandbox's own module alone. So `library(actors)` passes only the predicates declared safe.
   - Found by the same review on the gated build: `clause/2` given a head bound as the goal ran, as in `H = webnodes:node(A, _), clause(H, true)`, read any module's dynamic facts, every entry's key in `node/2` among them, as the check passes `clause/2` of a variable head. Fixed in C: a sandbox's module carries its tag (`'$sandbox_module'/2`), and in a sandbox's task, `clause/2`, `retract/1` and `retractall/1` find only predicates of its own modules when called from its code, and only those and libraries' when called from a library's (`sandbox_db_barred()`). `current_predicate/1` of another module fails there. The node's own code, as an entry point, isn't held to it.
   - Found in building it: `may_spawn/8` lost the sandbox's module, so a goal that passed ran in `user`; `tests/misc/nodes_trust.sh` caught it, as the sandbox's `retractall(ledger(_))` took D's own facts.
   - Tests: `tests/sundry/sandboxed_reach.pl`, 36 checks with no network. With the hook off, 14 of its first 28 fail, among them the balance; with the run-time lookup off, 4; with the C bar off, 3.
   - Fixed after the review, on 2026-12-19, each of its probes run again on the fixed build:
     - A spawn's `code(Hashes)` is checked before `'$webnodes'` is taken: no more entries than its entry's `modules(Names)`, each well formed and on the list. 300,000 entries held the lock 2.3 s.
     - A supervisor can't be asked to start or stop a child by a sandbox's actor, nor by a restricted peer's send, as a supervisor on `names(...)` would run any goal as the node's code: `permission_error(send, supervisor_request, Msg)` for the actor, and dropped for the peer.
     - The actor predicates pass `safe_call/1` in a sandbox's task too, so an actor's goal built as it runs may send.
     - `sig_atomic/1` holds off a sandbox's limits and kills only if trusted code opened it, the node's own or a library that keeps state; one opened from the sandbox's modules, `user` or a stateless library gives way. In a setup, library code with a kill pending ran on 5 s after it; it ends at once now.
     - The memory limit counts at allocation, by an account (above): under 10 MB, `length/2` reached 2.6 GB before; strings doubled, a big bigint and many small strings, which weren't counted at all, end at the limit.
     - Bigints and password hashes pay from the budget (above): `X is 3^30000000` ran 8 s past a budget of 1,000 with a kill unheeded.
     - A sandboxed actor's timers end with it, as they held what its limit no longer counted: its timers to a Pid, kept on its thread's scheduler, are dropped, and those to a name or another node, each a task, cancelled. 150 timers of a 100,000-element list held 320 MB after their setter ended; now the setter ends at its limit, and 38 MB is left after. An actor that wants a later message waits for it.
     - Node down takes a peer's monitor facts in one sweep, 1.5 us a watch rather than 14: 40,000 watches held `'$webnodes'` 0.6 s, now 0.06 s. It stays under the lock, in the same step as the downs count, which keeps a newer connection's facts apart.
     - In `library(sandbox)`, so on main too: the check was quadratic in a goal's size, a 40 KB goal costing 1 GB on the reader; and a sent `:- table` directive and term-expansion hooks ran on a sandboxed text, changing the node's own tabled predicates. Fixed on main as d57a9976 (*Fixed on main*).
     - Tests: `tests/sundry/task_limits.pl` has 19 more lines (36 in all), `tests/sundry/sandboxed_spawns.pl` 4 more, `tests/sundry/sandboxed_reach.pl` 1 more, and `tests/misc/bigint_work_fuzz.pl` checks bigint results by identities, plain and under a budget. Each new check was seen to catch its fix undone.
     - Left: `max_rate` bounds what a peer sends, not what its sandbox's actors send; and the budget's builtins, above.
   - Found by a second review, on 2026-12-19 at 6ba3e27f, each probed on two nodes over the wire, and fixed:
     - A peer's error answer to a spawn, a lookup or code was raised on the caller as sent, and `error('$abort'(_), _)` passes `catch/3`, so a restricted peer ended the caller, the main query included. Such an answer is taken as none now (`peer_ball/1`), and a reason `exception(B)` of such a ball, which `'$actor_started'/2` raises, drops its term, as an unbound reason does.
     - Refs are `'$ref'(Pid, N)`, N counted, so a restricted peer could answer a listed actor's `actor_call/3,4` to any other actor with a `'$reply'` of its own, as C lets a reply in while its ref is open, whoever sends it, or fail the call with a `down/3`. A sandboxed actor could do the same by name. `'$actor_msg_kind'/2` now sorts such a sender's message: a reply or a `down/3` under a ref goes only to an actor whose call or monitor is on one of the peer's actors under that ref, a call's reply only to the sender's own actor, and `exit(Pid, Why)` and any other `'$'` term, as a node request's answer or `'$gen_stop'/1`, are dropped for a peer and raise `permission_error(send, message, Msg)` for an actor.
     - A sandbox whose list named `'$pg'` could send the group actor what only a peer's reader gives it, so make any Pid a member of any group, drop a peer's members, or have the node dial any URL. A sandbox's actors may no longer reach `'$pg'` by name.
     - On main too: the HTTP server read each request's head, and did each TLS handshake, in its accept loop, so four quiet connections kept a dial waiting 10 s, and a string formal, as in `error("$abort", _)`, passed `catch/3` as an abort. Halt also joined a thread that `thread_join/2` was joining, a crash under ASan once the server's acceptor became a thread. Fixed on main as 4e3e0591, 9342b8c5 and 0a4a7849 (*Fixed on main*).
     - Not a fault: a big message seemed to keep memory, 4.5 MB a read of a 100,000-element list, up to about 320 MB. It was macOS's allocator caching freed large blocks; with `MallocLargeCache=0` it stays flat.
     - Tests: `tests/sundry/nodes_untrusted.pl`, 5 checks with no network.
   - Made ready for the merge on 2026-12-20. A local `actor_call/4` had grown 11% slower than main's, 6.4 us a call against 5.8, from the sandbox's two checks, the visible Pid and the monitor's second lookup. Now one `'$task_sandboxed'/1` guards both checks, the Pid an error names is made only for an error, and the call opens and closes its monitor by task id (`'$actor_call_open'/7`, `'$actor_call_close'/3`): 132 goals in the caller against main's 142, and 200,000 calls in 1.04 s against 1.10 s. Against main at 4e3e0591, in instructions, median of five: naive reverse and bigints the same, skynet 3% fewer on one thread and on four, spawns 3% fewer, ping-pong 10% fewer, and assert/retract 0.9% more, about 80 instructions a pair, from the check of a thread's memory account on each allocation (alloc_account_open()). The node and sandbox C is left out of builds without networking (C, Builds without nodes). AddressSanitizer and WASM builds pass `make test`, and the first `make misc` too.
   - Found by a review of the whole on 2026-12-21 at f80c0915, each shown between three nodes over the wire, and fixed:
     - A restricted peer ended a server it was only allowed to call. `'$call'(_, Request)`, with no From, passed as a plain message, as `actor_call/4`'s own check of a sandboxed caller gave that shape, and the server's `actor_reply/2` raised `instantiation_error`. A sandboxed actor could do the same by name. Such a call is refused now, dropped for a peer and `permission_error(send, message, Msg)` for an actor, and `actor_call/4`'s check names its caller.
     - A sandboxed peer ran a goal outside its budget, its memory limit and a kill. `freeze/2` held a loop on a variable given to `actor_spawn/2` as the Pid, which the spawn binds inside its `sig_atomic/1`, a block the library opened and so one that holds the limits off: the node ran at 100% CPU with the sandbox's thread held, and in a process of its own, under a 10 MB limit, it reached 494 MB. It needed `library(freeze)` in reach, as a library with no state is: called qualified where the node's own code had loaded it, or loaded by a sent module. A sandbox reaches neither `library(freeze)` nor `library(when)` now, whatever its entry lists, so none of its goals waits on a variable; `dif/2`, at whose binding only the library's own code runs, stays.
     - A sandboxed spawn binds its Pid and a monitor's Ref once it is done. Bound inside, a variable that `dif/2` held apart from the Pid to come failed the spawn with the child made but held for ever, and its place under `max_spawns` taken until node down. Its options are taken as written: `link(X)`, X unbound, is refused, where it was bound to `true`.
     - Tests: `tests/sundry/nodes_untrusted.pl` 3 more messages, `tests/sundry/sandboxed_reach.pl` 6 more lines, `tests/sundry/sandboxed_spawns.pl` 1 more. Each was seen to fail with its fix undone.
   - Known limits, recorded rather than built, as decided for the merge on 2026-12-20:
     - `max_rate` bounds what a peer sends, not what its sandbox's actors send.
     - The budget counts any builtin but bigint arithmetic and password hashing as one inference, however long it runs.
     - No back-pressure (by reading, not probed): a direct send to a peer writes on the sender's thread with no time limit, and answers to it queue without bound in the writer's mailbox, so a peer that answers ticks but never reads could stall its senders, `'$pg'` included.
     - A frame is parsed before the rate limit applies, and new functor names in it stay interned, about 77 bytes each.
     - The 16 handshake slots are each held for the handshake's time by a client with no key, and the next dial gets a 503.
     - A name with no key is refused before the HMAC is computed, so timing tells it from a bad MAC.
     - `tick(Ms)` from a peer has no upper bound, so a peer can switch off its own liveness check.

## Design: Erlang-style nodes for library(actors)

Actors in different tpl processes or machines send, link, monitor and spawn as if local, with Erlang's distribution model and Web Prolog's `Id@URL` Pid shape.

**Status: steps 1 to 6 of the order of work are built**, on branch `nodes` (steps 1 and 2 on 2026-12-13, steps 3 to 6 on 2026-12-14), merged into main on 2026-12-21; the rest is design. It grew out of the sketch of 10-12 December (`docs/actors-nodes.sketch.md`, tagged v4.1.1), which it replaces. Each claim about today's tpl was checked on main at `929192e2` with `tpl` v4.1.2-4, and SWI-Prolog 11.1, Scryer and GNU Prolog where it says so. The probe files aren't in the tree; each finding says what was run. A review the same day found eighteen faults, all corrected here. The six questions it left open were settled the same day (Decisions), and each keeps its options for a later review. A review of step 3 on 2026-12-14 found eleven faults, fixed the same day and noted where they fall, and one of step 4 the same day found seven, fixed the same day.

**In one line:** a Prolog library, `library(actors/webnodes)`, over `library(http/websocket)`, plus about 40 lines of C for two process-wide values. Once a node starts, local Pids are `Id@Node` wherever a user or a message sees them and stay integers inside. Exit signals, monitors and spawns cross the wire as control terms that the far node's connection reader applies, under Erlang's rules.

## What changed from the sketch

Probing and reading the code found these, each covered below:

- **Where Pids are converted.** The sketch said local calls take `Id@Self` but not where that form is made or matched. `gen_server_stop/3`, `gen_statem_stop/3` and `supervisor_terminate_child/2` resolve a Pid to an integer and then match messages that would carry `Id@Self`: the first two would wait for ever, the third would find no child. `'$gs_stop'/3` would take a server for a plain goal. Now there's one rule (Pids).
- **Four kinds of signal on the wire, not one.** A link's death, an `actor_exit/2`, a kill, and a monitor's `down` each need their own control term. A remote `down` sent the way the death path sends one today, as an ordinary message, would leave the watcher's facts behind. A link's exit has to be dropped once the link is gone, which an `actor_exit/2` must not be. Erlang's protocol makes the same split (`EXIT` and `EXIT2`).
- **The handshake signs the URL the connecting node dialled.** The sketch signed the name the far node claimed, and its alias rule accepted any claimed name. So a host that got a node to dial it could relay that node's answer to a real node and get in as it. With the dialled URL signed, the relay fails.
- **Each node start has an incarnation**, so a node that restarted and two nodes dialling each other at once are told apart and handled consistently on both sides.
- **The spawn reply comes from the spawned actor**, from its first act or, if it dies first, from its death path, so the reply arrives before anything else that actor sends. The caller's reader records the link and the monitor before passing the reply on, so an actor that dies at once can't leave half a link behind. A caller that died first leaves the child an `abandoned` exit.
- **Ticks and replies get a thread of their own.** Task actors aren't time-sliced by default, so a busy actor on the ticks' thread would get its node dropped.
- **Two values in C.** "Is a node up, and what's its name?" is asked on every spawn. A dynamic fact takes the module lock when threads run, which is what abf350a4 took off the spawn path. `bb_get/2` costs 125-180 ns here.
- **`library(http/thread_httpd)` needs a started hook**, so `node_start/1` can report a port already in use. `node_stop/0` has to wake the accept, since `http_stop_server/2` takes effect only at the next connection.
- **Cyclic terms are not accepted** (decided 2026-12-13). `~k` writes `X = f(X)` as `f(...)`, which reads back as `f('...')` with no error.
- **The sketch's "To settle" items are decided** below, and so are six questions the design raised (Decisions).

## Scope

In a first version: nodes over `ws://` and `wss://`, with a shared cookie; sends, links, monitors, exit signals and calls across nodes; remote spawns; registered names on other nodes (`Name@Node`); and node down handled as in Erlang.

Left out, as in the sketch: a global name registry, shipping code (Web Prolog's `src_text`), sandboxing remote goals (the cluster is trusted, as in Erlang; both came later, in Closing the gaps, 3, and *The sandboxed level*), Erlang's wire format (ETF), a Web Prolog dialect, and browsers as nodes. Also left out: builds without threads (Cosmopolitan; `http_upgrade_to_websocket/3` serves one connection at a time there), WASI (no sockets) and bare metal (no websocket library).

## Interface

`library(actors/webnodes)` (module `webnodes` rather than `nodes`, a name a user's own module may well have) exports `op(200, xfx, @)` and:

- `node_start(+Opts)` serves `ws://Host:Port/Path`, or `wss://` with `ssl(SSL)`, and returns once it is listening. Options:
  - `port(P)`, the port it listens on, required unless `name(URL)` gives one, written in it (Decisions, 2);
  - `path(P)`, by default the path written in `name(URL)`, or `/node` with no name (step 3's review: the port came from the name but the path didn't, so a name with another path couldn't be dialled);
  - `name(URL)`, the name other nodes use; by default made from `gethostname/1` (library(socket)), the port and the path. Here that gives `'MacMini.local'`, which other machines may not resolve, as with Erlang's `-name`, so a cluster gives `name(URL)`;
  - `cookie(C)`, required (Decisions, 1);
  - `ssl(SSL)`, a list, as `http_server/2` takes it;
  - `tick(Secs)`, default 60;
  - `max_message_size(Bytes)`, default 16 MB. `infinite` is refused, as the limit also covers the handshake (Decisions, 4);
  - `alias(URLs)`, further URLs that reach this node.
- **Behind NAT, port forwarding or a proxy, a node is named by the URL its peers dial.**
  - A dial by a URL that is neither the node's name nor an alias is refused with 1008 "not this node", as the handshake signs the URL dialled.
  - An alias only gets a dial accepted. The peer then knows the node by its name and Pids carry the name, so a redial after a drop goes to the name, which may not reach the node from there.
  - So give the dialled URL as `name(URL)`, with `port(P)` where the node listens, and give the node's other URLs as aliases.
  - Found 2026-12-14 from the Windows VM, which reaches the Mac at the NAT address 10.0.2.2. The Mac node named `127.0.0.1` refused the dial. Named `10.0.2.2`, it took the dial. Named `127.0.0.1` with `10.0.2.2` as an alias, it took the dial too, but the VM then knew it as `127.0.0.1`, which is the VM's own address.
- `node_stop/0` stops listening and closes every connection, with node-down rules for each. Actors keep running and keep their Pids. A later `node_start/1` must give the same name, and the refusal after a spawn doesn't apply to it.
- `node_self(-Name)`, `nodes(-Names)` (connected nodes), `node_connect(+URL)`, `node_disconnect(+Node)`. As built in step 3: `node_self/1` gives the name once one is set, after `node_stop/0` too, as Pids keep it, and fails before; `node_connect/1` succeeds if connected already; `node_disconnect/1` succeeds whether or not there was a connection.
- `node_monitor(+Node)` sends `nodedown(Node)` when the connection to `Node` goes, or at once if it can't be made. `node_demonitor(+Node)` stops that. As built, `Node` in the message is as the caller gave it, each call makes one that is sent once, as Erlang's `monitor_node/2` does, and `node_demonitor/1` takes back all of the caller's for that `Node`.
- After `node_stop/0` a send to another node is dropped, and nothing is dialled till the node starts again.
- A send to `X@URL`, where `URL` is another of this node's own URLs (an alias, `localhost`, or its name not normalised), is taken here as one by its name is, after `node_stop/0` too (step 3's review: as first built it dialled the node itself and was refused as `own name`).

What changes in `library(actors)` itself:

- Once a node is up, every Pid handed out is `Id@Node`, and `Name@Node` names an actor registered on that node, Erlang's `{Name, Node}`. Both are taken wherever a Pid is.
- `actor_spawn/3` takes `node(N)`.
- `actor_whereis(Name@Node, Pid)` asks the far node.

Errors:

- `node_start/1` with no `cookie(C)`: `existence_error(option, cookie)`. With no `port(P)`, when `name(URL)` gives no port either: `existence_error(option, port)`.
- The first `node_start/1`, if any actor has been spawned: `permission_error(create, node, Name)`. Once a name is set, a later `node_start/1` with it is allowed.
- `max_message_size(infinite)`: `domain_error(max_message_size, infinite)`.
- `node_start/1` with a name other than an earlier one: `permission_error(modify, node, Name)`.
- `node_start/1` in a build without threads: `resource_error(threads)`.
- `node_start/1` while the node is up, or while another `node_start/1` is under way: `permission_error(create, node, Name)`. `ssl(SSL)` not a list: `type_error(list, SSL)`. A `name(URL)` that isn't a `ws://` or `wss://` URL: `domain_error(node_url, URL)`; `tick(T)` not above 0: `domain_error(tick, T)`; a `port(P)` outside 1-65535: `domain_error(port, P)` (step 3).
- `node_connect/1` when the node can't be reached: `existence_error(node, Node)`, its context `context(node_connect/1, Why)` with `Why` as `dial/3` gives it, such as `closed(1008, "bad signature")` for a wrong cookie (step 3).
- `node_connect/1`, `node_disconnect/1`, `node_monitor/1` and `node_demonitor/1` before any `node_start/1`: `existence_error(node, Node)`, as for `X@Node` (step 3).
- `X@Node` used when no node has started: `existence_error(node, Node)`.
- `actor_alive/1`, `actor_property/2` or `actor_register/2` on a remote Pid: `domain_error(local_actor, P)`, as Erlang's equivalents raise `badarg`.
- `actor_recv/2` with `from(Pid)` naming a remote actor: `domain_error(local_actor, Pid)` (Decisions, 5).
- `actor_link/1` or `actor_unlink/1` with `Name@Node` for another node, when nobody there holds `Name`: `existence_error(actor, Name@Node)`, as for a local name (step 5). A link by name to a node that can't be reached gives `noconnection`, as one by Pid does.
- `actor_whereis/2` with `Name@Node` when `Node` can't be reached or goes down before it answers: `existence_error(node, Node)` (step 5).
- A cyclic term bound for another node: `type_error(acyclic_term, T)`, raised by `actor_send/2` (and so `actor_call/3,4` and `actor_reply/2`), `actor_exit/2`, and `actor_spawn/3` with `node(N)` for its goal and options.
- A term bigger than the far node's limit: `resource_error(max_message_size)`, raised by the same predicates, and nothing is sent.
- `actor_spawn/3` with `node(N)` when `N` can't be reached or goes down before replying: `existence_error(node, N)` (Decisions, 3). An error raised creating the actor there is raised here.

## Pids

The form a user or a message sees isn't the form the library keeps internally:

- **Before `node_start/1`**, a Pid is an integer, the task id, as today.
- **After it, every Pid handed out is `Id@Self`.** That covers `actor_self/1`, `actor_spawn/2,3`, `actor_whereis/2`, `actor_property/2`'s lists and `supervisor_children/2`, and every Pid the library puts in a message (`exit/2`, `down/3`, `'$from'/2`, `'$ref'/2`). Integers are still taken locally.
- **Internally,** facts and the C builtins keep a local actor as its integer and a remote one as `X@Node`. `'$actor_resolve'/3` takes any accepted form to the internal one. An integer, `Id@Self`, `Name` or `Name@Self` is local. `X@Node`, with `Node` not this node after aliases are looked up, is remote.
- **`'$actor_pid'(+P, -Pid)`** takes an internal Pid to the visible one: an integer gives `Id` or `Id@Self`, and anything else is unchanged. It is in C (see C).

The first `node_start/1` refuses once any actor has been spawned, as the sketch said. A supervisor started earlier holds its children as integers. Once a node is up their exits name them `Id@Self`, so `'$sup_msg'/4` would match none of them and would stop its whole tree at the first crash. A program starts its node before loading or running anything that spawns actors, as early as it can once the library is loaded.

Where each form is made or matched:

- `library/actors.pl`:
  - `actor_self/1`, `'$actor_spawn_task'/3`, `'$actor_spawn_thread'/3` and `actor_whereis/2` return `'$actor_pid'/2`'s form.
  - `'$actor_ref'/1` makes `'$ref'(Me@Self, N)`, unique across nodes.
  - `'$actor_died_facts'/2` names the dead actor in its visible form, and so does `'$actor_signal'/3` or `'$actor_kill'/3` when it puts `From` in an `exit/2`.
  - `actor_link/1`'s and `actor_monitor/2`'s `noproc` answers name the target in its visible form.
  - `actor_call/4` sends `'$from'(Me@Self, Ref)`, and its errors name the visible Pid.
  - `actor_property/2` maps its lists.
  - `supervisor_terminate_child/2` compares visible Pids, as its children list holds what `actor_spawn/3` returned.
  - `actor_recv/2` is `'$actor_recv'/2` (see C), whose `from(Pid)` takes `Id@Self` and binds an unbound Pid in its visible form.
  - `actor_send_after/4` sends `Id@Self` the C timer's way and a remote Pid the Prolog timer's way, which fires locally.
  - `actor_alive/1` takes `Id@Self`.
- `library/gen_server.pl` and `library/gen_statem.pl`:
  - `gen_server_stop/3` and `gen_statem_stop/3` resolve the server and then wait for `down(Ref, Pid, Why)` with the integer. They should match `down(Ref, _, Why)` instead (a Ref is unique) and name the visible Pid in errors.
  - `'$gs_stop'/3` and `'$sm_stop'/4` ask `'$actor_kind'/2` about `actor_self/1`'s Pid, which would be `Id@Self`. They should use `task_self/1`.

`@` as an infix operator, probed: with `op(200, xfx, @)` declared, `42@'ws://hal:3060/node'` reads, `writeq/1` writes it back the same, and `write_canonical/1` gives `@(42,'ws://hal:3060/node')`. The prefix `@foo` (`fy 100`) still works, and `@a@b` reads as `@(@(a),b)`. An operator in a module's export list reaches the importing module. Three things to know: `a:b@c` reads as `a:(b@c)`, both being 200; `a@b@c` is a syntax error (xfx); and `@` as an operand needs brackets, `current_op(P, T, (@))`, under the existing operator-as-operand rule. SWI 11, Scryer and GNU have no infix `@`. `library/actors.pl` declares the operator for its own clauses, and `library(actors/webnodes)` exports it.

## C

Two process-wide values in `src/bif_tasks.c`. No existing builtin changes behaviour, apart from the `task_recv/2` fix below:

- **The node's name.** `'$node_name'(?Name)`: with `Name` unbound it gives the name or fails; bound, it sets the name once, succeeds if the same name is set again, and fails for a different one. The name is kept as an interned atom, one per process.
- **Whether an actor has ever been spawned.** `'$task_create_actor'/3` sets it, and so does `'$actor_spawn_thread'/3`, through `'$set_actors_spawned'/0`, a builtin that does nothing else. `'$actors_spawned'/0` reads it.
- **`'$actor_pid'/2`**, as above, which builds `Id@Name` from those values.
- **`'$task_create_actor'(Goal, Id, Pid)`** gives the new task actor's visible Pid as well as its task id, and refuses a bound `Pid` before making the task, as the `/2` it replaces did. Doing that in Prolog, with `'$actor_pid'/2` after the spawn and a check that `Pid` is unbound, cost about 1,800 instructions a spawn, 2% of skynet's instructions and its time. Built, skynet's instructions are 0.7% above main's and its time is the same.
- **`'$actor_recv'/2`** is `task_recv/2` with `from(Pid)` checked or bound against the sender's visible Pid when the message is matched. A first version rewrote `from(F)` in Prolog to a fresh `from(Id)` and converted after, but then an `F` the pattern also binds no longer chose the message: a message naming another sender was taken and the receive failed. Matching on the visible Pid also brought `from(Id@Other)`'s `domain_error(local_actor, _)` and `existence_error(node, _)` into C.
- **`'$byte_length'/2`**, in `src/bif_predicates.c`, gives an atom's or a packed string's length in bytes of UTF-8, which the string holds, slice or not. The writer checks each frame's size with it in O(1). Without it, a frame's size took a Prolog fold over its characters, as `library(http)` counts a body, or a read through a string stream for its byte position, 42 ms for a 7 MB frame (built in step 2).
- **`task_recv/2`'s `from(Pid)`** is looked up again when a message is matched. It was read once, as the options were parsed, so a `Pid` the pattern bound was bound a second time: `task_recv(m(P), [from(P)])` took `m(other)` and gave the sender, or crashed (SIGSEGV) on `m(Me)`. Found reviewing step 1; it is on main too.

Why C, measured over a loop of a million on this Mac:

- a dynamic fact check costs 0-45 ns with one thread, but takes the module lock when threads run, and taking that lock off the spawn path was what abf350a4 did (skynet 4.5 s to 2.2 s on four threads);
- `bb_get/2` costs 125-180 ns;
- `current_prolog_flag/2` costs about 150 ns.

A visible Pid is made on every spawn.

**Builds without nodes.** `TPL_FEATURE_NODES` in `src/tpl_features.h`, on where networking is, so off in freestanding builds, leaves out the node's name and the sandboxes' C: `'$task_sandbox'/1`, `'$task_limits'/2`, `'$task_accounts'/0`, `'$sandbox_module'/2` and `'$stateless_library'/1` are absent, and the rest answer as for a process with no name and no sandbox: `'$node_name'/1` and `'$task_sandboxed'/1` fail, `'$task_may_reach'/1` succeeds, `'$actor_pid'/2` is `=/2`, as a Pid is its task id, and `'$actor_spawn_route'/2` sends any options the options way, so `library(actors)` runs as before; the allocator reads no account. That took what this branch adds to a freestanding image from about 18 KB to about 4.5 KB, estimated by compiling the freestanding sources for RV32 and the Pi 4, under the room CI's size checks leave (16 KB and 8.5 KB). CI then measured 4.1 KB on RV32 and 4.7 KB on the Pi 4; the last three of those cuts, made on 2026-12-20, took a freestanding build on arm64 from 6.1 KB over main to 4.2 KB. Built with nodes off on a hosted build, `make test` fails only the seven node and sandbox tests.

## Wire

### Upgrade

- The node's handler, at its path, answers 403 to a request with an `Origin` header. Browsers always send one and nodes never do. Probed: the header arrives as `origin(Text)`, and `http_reply(forbidden(_))` refuses the upgrade.
- It answers 400 before upgrading when the request offers no `tpl-node` dialect it has, tpl-node.2 or tpl-node.1 (Closing the gaps, 3), since `http_upgrade_to_websocket/3` upgrades with no subprotocol when nothing offered matches. Both read every `Sec-WebSocket-Protocol` header, as a client may split its offer over several. Probed: offering `web-prolog` upgraded with `subprotocol(null)` on both sides. The dialling node closes with 1002 if it gets `subprotocol(null)`.
- `max_message_size` is fixed at `ws_open/3` and there's no way to change it after, so the node's limit holds during the handshake too.
- So, built in step 2, the handshake refuses before parsing it any frame over 4096 bytes (`too_big`, by `'$byte_length'/2`) and any that isn't one handshake term over atoms and numbers (`bad_frame`): `challenge(`, `reply(` or `ack(`, then outside quoted atoms only lower case letters, digits, commas, spaces, `)` and a last `.`, and no backslash or `0'c` that could end a quote where the check doesn't see it end. A peer not yet authenticated then can't add a functor or variable name to the atom table, and its plain atoms stay text (see The atom table, below). Such a frame is still read in full, up to the node's limit, as Decision 4 keeps one limit.
- The server reads each request within 5 s, not `http_server/2`'s default 60 s. It still serves one request at a time, but since main's 4e3e0591 it reads each connection's TLS handshake and head on a thread of its own, so a silent connection holds up no other node's; the 5 s frees its place sooner among the 16 one address may hold.
- Each upgraded connection gets a thread before it has proved anything, so at most 16 may be in their handshake at once, and the handler answers 503 to the next.

### Handshake

Each node makes an incarnation, 16 random bytes in hex, at `node_start/1`. Once the 101 is through, A is the accepting node, C the connecting one, and U the URL C dialled:

1. A sends `challenge(AName, AInc, AMax, Na)`.
2. C sends `reply(CName, CInc, CMax, U, Nc, MacC)`.
3. A checks `MacC`, then normalises U and checks that it is one of its own URLs: its name, an `alias(_)`, or `ws(s)://localhost` or `127.0.0.1` at its port and path, each normalised the same way. The MAC comes first so a peer without the cookie can't learn which names A answers to. Then A applies the connection rule (below) and sends `ack(MacA)`.
4. C checks `MacA` and applies the connection rule. If U isn't `AName`, C records U as an alias of `AName`.

`AMax` and `CMax` are the two nodes' `max_message_size` in bytes, which the writer checks (see Messages). A reader takes `infinite` there too, though no node sends it yet (Decisions, 4). Normalising a URL means writing the scheme and host in lower case, the port always, and the path with no trailing slash, so `ws://HAL/node/` dialled for `ws://hal:80/node` passes. Names and aliases are kept normalised.

How the pieces are made:

- `Mac` is `hmac_sha(Cookie, Data, Hash, [algorithm(sha1)])`, sent as lower-case hex.
- `Data` is `mac(Role, AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc)` written with `~k`, where `Role` is `connect` or `accept`.
- Nonces come from `crypto_n_random_bytes(16, Bs)`.

Probed: `hmac_sha/4` with SHA-1 gives 20 bytes. That SHA-1 needs no TLS comes from the source (`src/sha1.c`, and the comment at `src/bif_predicates.c:5482`), not from a build without TLS.

Why sign U:

- In the sketch, C signed the name A claimed. A host M that got C to dial it (a Pid naming M, in any message) could open a connection to A, pass A's challenge on to C as its own, and hand C's answer back to A. A would check C's signature over A's own name and let M in as C.
- With U signed, C's answer is over M's URL, which A refuses.
- The role and both nonces still stop a node's answer being reflected back to it on a second connection. A signs nothing until C has proved itself.

Built in step 2, each side also refuses a peer that gives one of its own URLs as its name (`self`, "own name"). A node's own challenge passed back to it through a relay then gets no signature at all, where the check on U alone refused it only at the far side.

As built, `upgrade/3` is the node's HTTP handler, `dial/3` connects, and `accept_handshake/3` and `connect_handshake/5` are the two sides. Each gives `ok(peer(Name, Inc, Max))`, or `refused(Why)` with the WebSocket closed: `bad_mac` ("bad signature"), `not_this_node(U)`, `self`, `unexpected(Term)` (a term out of order, a bad field, or a binary frame, ping or pong), `timeout`, `bad_frame` (all 1008), `too_big` (1009), `subprotocol` (1002, from the dialling side), or the peer's own `closed(Code, Text)`. `dial/3` also gives `bad_url` and `connect(Error)` before any handshake.

A wrong signature, a U that isn't A's, a term out of order, or no answer within 10 s closes with 1008. The 10 s is a time limit over the whole handshake, as built in step 2: the stream's timeout alone bounds only each wait for bytes, which a peer sending a frame a byte at a time would renew. A refusal sends its close with `ws_close/3`, which then reads and drops what the peer sends till its close or end of file, for at most 2 s, since a close with bytes unread is a reset that can lose the close frame. The cookie never goes on the wire. After the handshake nothing protects the frames, so `ws://` is for a trusted LAN only, as Erlang's distribution without TLS is; `wss://` for anything else.

### One connection per pair of nodes

When a handshake completes on either side, under the registry's mutex, any other connection or dial to the same peer is dealt with like this:

- **The other one is up, with a different incarnation of the peer.** The peer restarted, so the old connection goes down (node-down rules, `noconnection`) and the new one is kept.
- **The other one has the same incarnation.** Both nodes dialled each other at once, or one dialled by an alias not yet known. The connection kept is the one dialled by the node whose name is greater in standard order. The other is closed with 1000 `duplicate` and no node-down, as the peer is still there.
- **The other one is this node's own dial, still in progress**, to that name or a known alias of it, so the peer's incarnation isn't known yet. This is the usual case of two nodes dialling at once, and it counts as the same incarnation.
- **The other one was dialled by the same node as this one** (found building step 3). A node dials only when it holds no connection, so that node has given the other up, as after `node_disconnect/1` when its close hasn't reached this side yet. The new one is kept and the other goes down (node-down rules).
- A applies this at step 3, before its `ack`, so a refused dial never completes at C, as Erlang's `nok` does. A dial that loses wakes its waiters once the winning connection is up. If that never comes, as when the winning dial fails, they fail at the 10 s dial limit.

Both nodes compare the same names and incarnations, so both keep the same connection.

As built in step 3, each side applies the first, second and fourth rules when its own side of a handshake completes, rather than A before its `ack`. Both sides see the same names, incarnations and diallers, so both keep the same connection; a dial that loses still completes and is closed as a `duplicate`, and its waiters use the winner. Two cases are left for step 6. A dial by an alias not yet known, made by the node that holds the other connection, counts as the fourth rule's case, so the older goes down with node-down rules though the peer is still there. And a peer that gives a connection up and redials before this side has read its close, when this node dialled the older one, falls under the second rule, which may keep the older, closing one, and then both go down. As first built, the newer always replaced the older, so two nodes dialling at once each kept a different connection and both went down, with node-down rules on each side.

As built in step 6, both cases are settled with one addition to the wire. The dialling node learns the peer's name and incarnation from its `challenge`, before it answers; if it already holds a connection to that incarnation, or a handshake from it whose `ack` it has sent and not yet registered, as when it dialled an alias it didn't know or both dialled at once, it closes with 1000 `duplicate` before its `reply`. Once that connection is registered, and if the URL isn't the peer's name, it asks the peer over it with `url(Ref, U)` whether the URL is one of its own, as the `challenge` isn't signed and anyone can replay one; on `yes` it records the URL as reaching the peer and its waiters use that connection, and on `no` they are refused with `not_this_node`, as the handshake would refuse them. The accepting side marks a handshake acked before sending the `ack`, so the dialler sees the mark before its peer, which registers on reading the `ack`, can register too. Neither side registers anything, so neither runs node down. So a dialler that does answer holds no connection to the peer, and the accepting node knows it has given any older one up. If the accepting node dialled the older one itself, it tells that case from both nodes dialling at once by when it registered the older: before the handshake began, the peer has given it up, and it goes down with node-down rules, as the peer's own did; after, both dialled at once, and the second rule applies, as on the peer. Each registration is counted, and the accepting side notes the count as its handshake begins. The third rule and applying the rule before the `ack` stay as built in step 3, as a duplicate closed after its handshake loses nothing.

Found after step 7, chasing a rare node down in the `crossings` test: in a duplicate swap the registry took the older connection out before putting the newer one in, and a reader that doesn't take the mutex, as `node_monitor/1` looking up the connection its dial woke it for, could find neither and take that as node down. The newer now goes in first, as node down's counts do, and `nodes/1` drops the name it may see twice for that moment. An accepted handshake's acked mark likewise comes out only once its connection is in, and a dialler reading a `challenge` looks for the mark first, as each lookup sees the database as it was when that lookup began, so it always finds one or the other and stops there. Wherever the older goes down with node-down rules, it still comes out before node down raises its count, so no reader pairs the older connection with the newer count.

Found next: two dials at once from one node to one peer by two of its URLs, as its name and `localhost`. Dials are joined by URL, so both ran, and the dialler's check at the `challenge` saw neither, as it looked only for connections and accepted handshakes. Both registered on each side, the second replacing the first with node-down rules; where the two sides registered in different orders, each closed the one the other kept and none was left. A dial past its `challenge` now marks itself, and the check and the mark are made together under the mutex, in place of looking for an acked mark first. A second dial to the same incarnation stops at its own `challenge` and closes, as a dial by an alias not yet known does, and waits for the first to end, by twice the handshake time. If the first's connection is then in, the second uses it, asking the peer over it whether its URL is one of the peer's own; if not, as when the peer refused the first's URL, it dials again, three dials in all at most, and not once the node has stopped or restarted. A failed handshake's marks come out before the wait for its close, so whoever waits on it goes on at once. Two other options were weighed and dropped. Stopping the second and joining the first, as for an accepted handshake, fails it with the first, and as the `challenge` isn't signed, a server replaying a peer's could then fail dials to that peer. Waiting with the connection open and going on with the same `challenge` stretched the time between the peer's count of registrations and the dialler's check from one hop to seconds, which the rule for dials that cross doesn't allow for; a fresh dial takes a fresh count. What stays: a first dial that stalls, or a server that replays the peer's `challenge` and then stalls, holds a second back for as long as the first takes, up to the handshake time, which can run past the time the second's callers wait for it, as `node_connect/1` does for the handshake time; they are refused with `timeout` though the second connects once the first ends.

Found with the crossings fix, the same order elsewhere: a member joining a group again with a new card was taken out before it was put back, so `pg_members/2` in another thread could miss it (about one look in fifty, changing a card in a loop), as could a peer's members as its `'$pg'` sent them all again, `own/1` as `node_start/1` set it, which a send to an alias of this node reads, and `code_text/4` as a module's file loaded again, which a spawn with `code(Modules)` reads. Each now puts the new fact in first and then takes out the old ones, counted before; one writer at a time does that, `'$pg'` or the mutex's holder, so the count holds, and a reader sees the old, the new or both for that moment, never neither. `pg_members/2` sorts, so a member seen twice with one card is listed once.

Found on 2026-12-19, as the `crossings` test failed once with both nodes told of a node down: the side that registers the second of two crossed connections closes the one it drops as a `duplicate`, and that close can reach the other side before it has registered its own copy of the one kept, as the `ack` it waits for comes on the other connection, read by another thread. That side took the close as node down, then registered the kept one as new, with a second `nodeup`. A reader ended by a `duplicate` close now looks, under the mutex, for this node's side of a handshake to the same incarnation, past its `challenge` or acked, and waits for it as long as a second dial waits for a first: registered, it swaps the closed one out as a duplicate with no node down, as had it come first; failed, the closed one goes down then. A close for any other reason goes down at once, as before. The closed connection stays registered while its reader waits, so a reader without the mutex still always finds one, and what is sent on it still reaches the peer, whose reader goes on reading after its own close. `tests/misc/nodes_swap_close.pl` holds a peer's `ack` back to make that order every time. In a stress run of crossings, counting node downs on both sides, it happened in 4 rounds of 100 before and none of 80 after.

Found on 2027-01-01, from a `crossings` run that lost one message on 2026-12-30 with no node down: a sender looks up the connection and then writes on it, with no lock between the two, and a duplicate swap could close that connection in between. The frame then went out after this side's own close, which a peer may never read, and the write reported success. With up to 30 ms between the lookup and the write, 86 of 200 crossings lost a message. A control term could be lost the same way, and so could whatever the writer still held when the reader closed the socket. A node's own frames are now refused once this side has sent its close, as they are on a connection that has gone (`'$ws_write'/4` with Code 1; `ws_send/2` still sends them, as SWI-Prolog's does), and the sender sends again on the connection that took its place: for a message or an exit signal, one to the same incarnation, and for the rest, while no node down has run since the caller connected. A refused frame never reached the peer whole, so none arrives twice. What a death path or a reader owes is given to the writer under the mutex, so it is queued before the close a swap gives that writer, and the reader of a connection swapped out waits, up to the handshake time, for its writer to end before it closes the socket. With the same pause, 200 crossings now lose none. `tests/misc/nodes_swap_frames.pl` holds 20 messages, a monitor, an exit signal and a lookup's answer behind a large frame as a swap closes their connection; all were lost before. Two messages sent around a swap may still arrive out of order, as before, since they may go on different connections.

A Pid of a node that has restarted can name a new actor there, since task ids start again from 1. Erlang's Pids carry a creation number for this; ours keep the `Id@URL` shape. Links and monitors to the old node are told `noconnection`. Pids held in variables aren't, and this is documented.

### Messages

Each term is one text frame: `ws_send(WS, prolog(T))`, which writes `~k .`, and `ws_receive(WS, M, [format(prolog)])`.

Probed, a round trip through `~k` and `read_term/3`:

- A test set came back `=@=`: strings, shared and fresh variables, bigints, `-(3)`, `- a`, `'[]'`, `'{}'`, `'|'`, `','`, `end_of_file`, operators as atoms, and Pids inside refs.
- **Size.** Lists and strings are written as nested `'.'/2`, 7 bytes a character. A 1 MB string is 7 MB on the wire, written in 40 ms and read in 275 ms. A list of a million integers is 11.9 MB, read in 309 ms. Lists that deep read back without trouble.
- **The limit.** Under the default 16 MB limit, a single string can be at most about 2.3 MB.
- **Other systems.** Scryer's and GNU's `write_canonical/1` write lists the same way. SWI's writes `[1,2]`, and SWI reads `'.'(a,[])` as something other than a list.

The encoding belongs to the dialect, so a later `tpl-node.2` could use list and string notation. That needs a write option tpl lacks: `dotlists(false)` is a domain error today.

- **Cyclic terms are not accepted.** The dialect's writer checks `acyclic_term/1` before writing anything and raises the error above. A death path can't raise, so a cyclic exit reason goes out as the atom `cyclic_term`. As built in step 4 that is only a guard: no death reason can be cyclic, as the death path cuts a ball at its cycle (a cyclic ball arrives as `exception(f(f(...)))` or deeper) and `assertz/1` refuses a cyclic exit reason with `representation_error(cyclic_term)`. A received frame can't hold a cycle, as text has no way to write one. Local sends still take cyclic terms, as `task_send/2` copies them (Decisions, 6).
- **Attributes** are dropped: a frozen variable goes as a plain one.
- **Size is checked by the sender.** The writer compares the frame's length in bytes, from `'$byte_length'/2` (see C), with the peer's limit from the handshake. A bigger one raises `resource_error(max_message_size)` and nothing goes, so one actor's big message can't close the connection with 1009 and take the node down for every linked actor. A death path can't raise, so an exit reason that is too big goes as the atom `too_big`.

### Control terms

Every Pid on the wire is `Id@Node`. `Name@Node` is also allowed as the target of `send`, `link`, `monitor`, `exit` and `kill`. The reader resolves targets against its own node.

As built in step 4:

- `Name@Node` is taken by `send`, `monitor`, `exit` and `kill`. A monitor is matched by its Ref, so its `down` names `Name@Node`, as Erlang's names `{Name, Node}`. A link by name waits for step 5: its facts name a Pid, and the `link_exit` names the Pid the name stood for, which the linker's fact wouldn't match, so `actor_link/1` and `actor_unlink/1` raise `domain_error(remote_pid, Name@Node)` till `whereis` can look the name up first. The reader takes only `Id@Node` in `link`, `unlink` and `link_exit`. As built in step 5, `actor_link/1` and `actor_unlink/1` look a `Name@Node` up with `whereis` first and then link or unlink the Pid, so the wire still takes only Pids for a link.
- The reader names the sender `Id@Name`, `Name` being the peer's name, whatever node the term gave, so node down finds every fact a peer's terms made.
- What the reader owes (`link_exit(To, From, noproc)`, `down(Ref, To, noproc)`) and what a death path sends (`link_exit`, `down`, `demonitor`) are given to the connection's writer as text, so neither waits on the socket, and a death path doesn't raise. A reason that makes the frame too big for the peer goes as `too_big`. What the reader owes goes on the peer's registered connection, if it is still to the incarnation that asked, not the reader's own: after both nodes dial at once the reader's may be the one dropped, whose writer has stopped (step 4's review).
- `link_exit`, `exit`, `kill` and `down` with an unbound reason are ignored, as `actor_exit/2` refuses one (step 4's review).
- `demonitor` and `down` are matched by Ref and taken only for the peer's own actors.
- A `link` or `monitor` from the peer goes in, under the `'$webnodes'` lock, only if no node down for the peer has run since the reader's connection came up. Node down takes the facts under the lock, so it either takes it or ran first and it never goes in; the reader, reading what was already on its socket, could otherwise record it after node down had run, which would leave it for ever (step 5; it was a gap of step 4's). Each reader keeps node down's count for the peer as its connection was registered, and compares. Step 5 recorded the fact and took it back after instead, but a link is kept once, so that could take back one a newer connection had recorded (step 5's review).
- `spawn`, `spawned`, `whereis` and `whereis_reply` are built in step 5, as Remote spawn has them. `whereis_reply` carries the far node's form of the Pid, `Id@Name`, and the caller's reader names it by the connection's name, as it does a sender.

| Term | Sent by | The receiving reader |
|---|---|---|
| `send(To, Msg)` | the sender | `task_send/2` to `To`; a dead actor or unknown name drops it, as Erlang's `{Name, Node} ! Msg` does, with `task_send/2`'s existence error caught |
| `link(From, To)` | the linker | records `'$actor_link'(To, From)`, then checks `To` is alive; if it isn't, it takes the fact back and the writer sends `link_exit(To, From, noproc)` |
| `unlink(From, To)` | the unlinker | retracts that fact |
| `link_exit(From, To, R)` | a linked actor's death path | retracts `'$actor_link'(To, From)` and, only if it was there, applies the signal with `'$actor_signal'/3` |
| `exit(From, To, R)` | `actor_exit/2` | applies the signal with `'$actor_signal'/3` |
| `kill(From, To, R)` | `actor_exit(P, kill)`, a supervisor's shutdown | `'$actor_kill'/3`, which a trap doesn't stop |
| `monitor(Ref, From, To)` | the watcher | records `'$actor_monitor'(To, Ref, From)`, then checks `To` is alive; if it isn't, it takes the fact back and the writer sends `down(Ref, To, noproc)` |
| `demonitor(Ref, To)` | `actor_demonitor/1,2`, a watcher's death path | retracts that fact |
| `down(Ref, Pid, R)` | the target's death path, or the writer | retracts the watcher's `'$actor_watch'/3` and `'$actor_monitor'/3` and, only if they were there, sends `down(Ref, Pid, R)` to it |
| `spawn(Ref, From, M:Goal, Opts)` | `actor_spawn/3` with `node(N)` | passes it to the `'$node'` thread |
| `spawned(Ref, ok(Pid)\|error(E)\|need_code(Missing))` | the spawned actor, or the writer | records the caller's link and monitor facts from the pending table, then wakes the caller; `need_code` is tpl-node.2's (Closing the gaps, 3) |
| `whereis(Ref, From, Name)`, `whereis_reply(Ref, Pid\|none)` | `actor_whereis/2`, the writer | look up and answer, or wake the caller |
| `url(Ref, U)`, `url_reply(Ref, yes\|no)` | a dial stopped at the challenge (step 6), the writer | answer whether `U` is one of this node's own URLs, or wake the dial |
| `code(Ref, From, Texts)`, `code_reply(Ref, ok\|error(E))` | a spawn with `code(Modules)` answered `need_code`, the writer | tpl-node.2's: pass the texts to the `'$node'` thread to load, then answer, or wake the caller (Closing the gaps, 3) |
| `tick(Ms)` | the writer | sets the reader's timeout to the longer of its own tick and `Ms` milliseconds, if that changes it |

The reader records before it checks, as `actor_link/1` and `actor_monitor/2` do. Checking first would let a target die in between: its death path would run without the fact, the fact would then stay for ever, and no `link_exit` or `down` would ever go.

Dropping a `link_exit` once the link is gone makes `actor_unlink/1` take effect at once on its own side, as Erlang's unlink protocol does. Dropping a `down` once the watch is gone does the same for `actor_demonitor/1`.

### Liveness

- The writer task sends `tick(Ms)`, its node's tick in milliseconds, at once and then whenever `Tick/4` passes with nothing else to send, so its peer hears from it at least that often. The reader's stream has `timeout(Tick)` till the peer's first `tick(Ms)`, and then the longer of the two ticks, so a silent peer is down after about the longer tick, and nodes with different ticks don't take each other as down. As first built, ticks carried no value and a cluster had to give the same `tick(Secs)`, as Erlang's give the same `net_ticktime`; step 3's review changed that, since a node with `tick(2)` took a peer with the default 60 as down every 2 s.
- Probed: with `timeout(1)`, `ws_receive/3` raised `error(timeout_error(read, S), ws_receive/3)` after 1.0 s, and the WebSocket still read and wrote after that.
- Ticks aren't WebSocket pings, as a ping must be answered, which would make the reader write. The reader reads with `'$ws_read'/4`, as step 2's `read_frame/2` does, and answers neither a ping nor a close, where `ws_receive/3` answers both.

## Inside tpl

### Threads and tasks

- **The server thread** runs `http_server/2`, detached, with `timeout(5)`. It is started with a new `started(Goal)` option of `library(http/thread_httpd)`, called with the bound port once the socket is open. `node_start/1` waits for that, or for the error, so a port already in use is raised to the caller. As built, the thread isn't detached, so `node_stop/0` can join it and a restart finds the port free, and it waits in `started` till `node_start/1` has recorded the node, so no request finds it half made.
- **The `'$node'` thread** is a plain thread with alias `'$node'`. It isn't an actor, so user code can't link to it or kill it. It holds the task actors spawned from other nodes. It lasts as long as the process. `node_stop/0` leaves it running, as the actors on it would end with it.
- **The reader** is one thread per connection: the guard thread `http_upgrade_to_websocket/3` makes for an accepted connection, or the dial thread for an outgoing one. It is the connection's only reader. It does the handshake, then reads a term, acts on it locally and loops. After the handshake it never writes.
- **The `'$node_io'` thread** holds one writer task per connection and nothing else. Task actors aren't time-sliced by default (`task_time_slice` is 0, probed). A writer sharing a thread with a busy actor would stop sending ticks, and the peer would drop the node. As built after step 3's review, its loop catches errors, cancels a writer whose asker has gone, and a connection whose writer doesn't come within 5 s is closed; if the thread ends, the next connection starts it again, and the peers of the old connections take them as down once their ticks stop.
- **The writer task** is a task of the connection on `'$node_io'`. It sends what the reader owes (`noproc` answers, `whereis_reply`, spawn errors), the ticks, and `node_disconnect/1`'s close. A task parks on a full socket without holding up the others.
- **A sender** writes on the connection itself (`send_frame/4`). The write turn keeps frames whole, one sender's frames go out in order on the one connection, and a task sending to a full socket parks, which gives backpressure. This is the sketch's reasoning, unchanged.

Why the reader never writes: otherwise both nodes' readers could block writing while each side's sender held the write turn on a full socket, and neither would read again.

`node_stop/0` calls `http_stop_server/2`, which takes effect only once the accept returns. So it then connects once to its own port and closes, which wakes the accept. With `ssl(_)` that connection's TLS handshake fails, and the loop goes on to its stop check just the same. The server used to answer a connection that closed before any request with a 400 to a stream already gone, and print the error; built in step 3, it closes such a connection without a word.

When the connection ends (a close, end of file, a timeout or a read error), the reader applies the node-down rules and then calls `close/1`, without the close handshake. A writer parked on a full socket holds the write turn, and `ws_close/3` would wait behind it.

### Registry

Dynamic facts in module `webnodes`, changed under mutex `'$webnodes'`:

- `conn(Name, Inc, Max, WS, Writer, Dialler)`, `Max` being the peer's limit, which each send checks against;
- `dialled_as(URL, Name)`, the node the URL reached when last dialled;
- `dialling(URL, Waiters)`, each waiter a `Task-Ref` pair;
- `pending(Ref, Node, Caller, Kind)`, from step 5. As built, `Node` is the peer's name, as node down finds them by it, and `Kind` is `spawn(Link, MRef)` or `whereis`; `spawner(Id)` holds the query of the `'$node'` thread.

Step 3 added `node(Self, Info)` while the node is up, `own(URLs)` for the node's own URLs (kept after `node_stop/0`), `starting` while a `node_start/1` is under way, `watcher(Name, Task, Node)` for `node_monitor/1`, `io_task(Id)` for `'$node_io'`'s query, and `slot(Ref, Deadline)` for the limit of 16. A slot never given back, as when the upgrade's thread can't be made, is taken back once the handshake's time and 5 s more have passed; as first built, a count leaked such slots and after 16 the node answered 503 for good. A connection's watchers are taken in the same locked step as the connection, so a `node_monitor/1` set on a newer one isn't told.

Each remote send reads `conn/5`, which takes the `webnodes` module's lock briefly when threads run. That is fine for a first version, and a per-thread cache can come later if a benchmark asks for it.

### First use

A send, link, monitor, spawn or `whereis` to a node with no connection does this:

1. Under the mutex, it joins the dial in progress, or starts a dial thread.
2. It waits with `task_recv/2` for `'$node_dialed'(URL, R)`. A task parks while it waits, so the other tasks on its thread run. An inline `http_open_websocket/3` would block the thread through the connect and the handshake.
3. The dial has 10 s for the connect and the handshake together. A waiter that gives up takes itself off the list; if the dial has taken the list already, its answer is on the way, and it waits for that rather than leave it in its mailbox. Since main's 7315aed4 (merged as b83f92c2), the time limit covers the TCP connect and a TLS handshake too, which now wait in C as reads do. A dial to an address that never answers, or to a server that never speaks TLS, ends at 10 s, and its thread ends with it. Before, both blocked in C for as long as the OS allowed (about 75 s for a connect on macOS), which held the dial thread though waiters failed at 10 s. `actor_call/4` dials first with its own timeout, if that is less, so a node that takes the connection and never answers gives `timeout_error` at the call's timeout, not `noconnection` after two dials of 10 s each (one for the monitor, one for the send). Found by the README's review, 2026-12-17; tested by `tests/misc/nodes_dial_timeout.pl`.

If the dial fails:

- a send is dropped;
- a link applies `noconnection` to the caller, as Erlang's does;
- a monitor answers `down(Ref, Pid, noconnection)`;
- a spawn or `whereis` raises `existence_error(node, N)`;
- a link or unlink by `Name@Node`, which needs a `whereis` first, does as a link by Pid does (built in step 5).

### Remote spawn

1. The caller records `pending(Ref, N, Me, spawn(Opts))` and sends `spawn(Ref, Me@Self, M:Goal, Opts)`.
2. The far reader passes it to `'$node'`, which creates the actor with goal `'$node_spawned'(Ref, From, M:Goal)`, marks it with `'$task_actor_facts'/1` and records `'$node_owed'(Pid, Ref, From)`. A link and a monitor from `From` are recorded before the actor runs, as Erlang's `spawn_link` is atomic. `name(_)`, `trap_exit(_)` and `thread(true)` apply as they do locally. The goal runs in code already loaded there.
3. Whichever comes first, the actor's first act or its death path, takes `'$node_owed'/3` with `retract/1` and sends `spawned(Ref, ok(Pid))`. So the reply goes once, and before anything else from that actor. The death path is needed because signals are unblocked before the goal runs (`'$actor_run'/2`), so a kill can come before the first act. Then the actor runs `Goal`. If the actor can't be created, the writer sends `spawned(Ref, error(E))`.
4. The caller's reader, on `spawned`, records the caller's half of the link and monitor and then wakes the caller with `'$node_reply'(Ref, R)`. The reader works one term at a time, so a `link_exit` from an actor that died at once, which follows on the same connection, finds the link fact.
5. Between recording the caller's facts and waking it, the reader checks the caller is alive. If the caller has died, the reader takes the facts back, and the writer sends `link_exit(Caller, Pid, abandoned)` and `demonitor(Ref, Pid)`, as Erlang sends `abandoned` for a `spawn_request` whose caller has gone.
6. Node down wakes every pending caller of that node with an error.

The task actors run on the `'$node'` thread, and `thread(true)` gives one a thread of its own.

As built in step 5:

- The `'$node'` thread is started by the first spawn from another node, and again if it has ended. Spawns that come while it starts are held for it, under the `'$webnodes'` lock, and it takes them as it starts, so nothing waits under the lock; step 5 waited there for the thread to start, holding up every connection's registry work meanwhile (step 5's review). A task actor that never yields holds up the spawns after it, as tasks aren't time-sliced; `thread(true)` avoids that.
- `actor_spawn/3` takes `node(N)` only for another node; for this one, by any of its URLs, it spawns here and ignores the option. `Pid` must be unbound, as for a thread actor.
- The caller sends its options less `node(_)`, after making `monitor(Ref)`'s Ref itself (`'$actor_ref'/1`), so a `down` from the far node matches the watch the reader records. A cyclic goal or options raise `type_error(acyclic_term, _)` before anything is pending, and too big a frame `resource_error(max_message_size)` once it is, taking it back first. A goal that isn't callable goes as it is and dies on the far node, as a local spawn's does; the far node answered nothing in step 5, so the caller waited till node down (step 5's review). The caller marks itself with `'$task_actor_facts'/1` before sending, as the reader records its facts from another thread.
- Pending is recorded before the frame goes and, as for a link, the frame goes only if no node down has run for the peer since the caller connected; otherwise, or if node down takes it while the caller waits, the caller raises `existence_error(node, N)`. A caller with nothing to answer waits without a time limit, as Erlang's does: only node down ends the wait. A wait cut short, as by `call_with_time_limit/2`, marks the request abandoned before taking it back, and the reader of the answer tells the child `abandoned`, as for a caller that has died and as Erlang's `spawn_request_abandon/1` does. If the reader or node down took the request first, its answer is on its way and is waited for, and a child it names is left the same way, unless the caller is being cancelled, as its death path then takes its facts. Step 5 left the request pending, so the answer came as a stray message and the caller could be linked to a child it never heard of (step 5's review).
- On the far node, `'$actor_spawn_for'/6` in `actors.pl` makes the actor with goal `'$actor_spawned'(Tag, From, Goal)` (the design's `'$node_spawned'/3`), and records `trap_exit(true)`, `'$node_owed'/3` and `From`'s link and monitor before the actor can run: inside `sig_atomic/1` with the task not yet scheduled, or before `'$actor_go'` for a thread actor. It then checks node down's count for the peer as the spawn's reader had it, and if a node down has run since, takes them back, cancels the actor and answers nothing, as the caller's own node down has told it. `name(N)` goes in last, so nothing can reach a thread actor by its name before its facts are in; step 5 registered it first, so a thread actor killed by name before `'$actor_go'` left its facts behind (step 5's review). An error, such as a name already held, takes the facts back, cancels the actor, and is answered `spawned(Ref, error(E))` and raised at the caller.
- The first act takes `'$node_owed'/3` and sends the reply inside `sig_atomic/1`, so a cancel can't come between and lose it, and sends it on the connection itself, so it goes before anything the actor sends. A death path sends it through the writer, ahead of its `link_exit` and `down`. Either goes only if no node down for the caller's node has run since the spawn came: `Tag` is `reply(Ref, D0)`, with node down's count as the spawn's reader had it, as refs are counted per task and so repeat after the caller's node restarts (step 5's review). The death path took `'$node_owed'/3`'s tag in a variable the clause used again for its watches and monitors, so a child that died before its first act told no monitor and left the fact (step 5's review).
- The caller's reader, on `spawned(Ref, ok(Pid))`, records the caller's half of the link and monitor, then wakes the caller if it is alive. If a node down for the peer has run since the reader's connection came up, which may have been before those facts went in, it takes back any left and tells the caller `noconnection`. A caller that has died leaves the child the `abandoned` exit and the `demonitor`, as above.
- Goals arrive as given: Trealla doesn't qualify a `0` meta-argument, so an unqualified goal is called on the far node as a local spawn calls it.

### Hooks in actors.pl

`library/actors.pl` gets one multifile `'$actor_remote'/1` with no clauses, and `library(actors/webnodes)` adds them. A remote Pid can exist only once that library is loaded and a node is up. Nothing in `actors.pl` knows a dialect. With no clause for an operation, as when `'$node_name'/1` was set by hand, it raises `existence_error(node, Node)`.

- **No remote I/O inside `sig_atomic/1` or `with_mutex/2`.** `actor_link/1` adds a link under `with_mutex('$actor_links', _)` inside `sig_atomic/1`. A `ws_send/2` or a dial wait there would park a task holding the mutex, with signals held. Each operation records under the lock and sends after it.
- `'$actor_resolve'/3` handles the forms in Pids.
- `actor_send/2`: a remote target goes to `'$actor_remote'(send(To, Msg))`. A send to a dead actor never fails, so a missing connection or a write error drops the message. Built in step 3, with `Name@Node` targets, which the far reader looks up, so a name nobody holds there is dropped.
- `actor_send_after/4` to a remote Pid is a timer task that sends when it fires (built in step 3). A cyclic message is refused when the timer is set, and one too big for the peer is dropped when it fires.
- `actor_link/1` to a remote Pid records `'$actor_link'(Me, Pid)` and sends `link`. It marks only `Me`, as `'$task_actor_facts'/1` takes integers. A remote actor that is already dead raises no error; an exit with `noproc` arrives instead, as Erlang's `link/1` does for a remote Pid.
- `actor_unlink/1` retracts the fact and sends `unlink`.
- `actor_monitor/2` records the watch and the monitor and sends `monitor`.
- `actor_demonitor/1,2` sends `demonitor` for each remote target.
- `'$actor_died_facts'/2`:
  - first sends any spawn reply still owed (`'$node_owed'/3`, built in step 5 as a dynamic of `actors.pl`, looked for only once a node has a name);
  - a remote linked actor gets `link_exit(Me@Self, Other, R)`;
  - a remote watcher gets a `down` control term, not `actor_send/2`;
  - each remote target of the dead actor's own monitors gets `demonitor`;
  - no `'$actor_link'(_, Me)` fact is kept for a remote peer.
- `'$actor_signal'/3`: a remote target gets an `exit` control term. This comes before `'$actor_traps'/1`, which takes any Pid not ours as trapping, so a remote link's death would otherwise become a message instead of a kill.
- `'$actor_kill'/3`: a remote target gets a `kill` control term.
- The reader and `'$node'` need versions of linking, monitoring and `'$actor_spawn_opts'/2` that take the watcher as an argument, as today's take it from `task_self/1`.
- `actor_alive/1`, `actor_property/2` and `actor_register/2` raise the local-only error for a remote Pid.

As built in step 4:

- `'$actor_target'/3` gives a local task id, as `'$actor_resolve'/3` does, or `X@Node` for another node's actor. `actor_link/1`, `actor_unlink/1`, `actor_monitor/2`, `actor_exit/2`, `actor_call/3,4`, `supervisor_terminate_child/2`, a supervisor's shutdown, `gen_server_stop/3` and `gen_statem_stop/3` use it, so each takes a remote Pid.
- `'$actor_node'/3` asks the hook, as `own(Node)`, whether `Node` is another of this node's URLs (an alias, `localhost`, or its name not normalised), so a link, monitor or exit by one is local, as a send by one has been since step 3's review.
- A remote fact names the actor by the connection's name, `X@Name`, as node down looks facts up by it, rather than as the caller wrote it. A link or monitor is recorded, then sent only if node down hasn't run for the peer since the caller connected, as `downs/2` counts; a duplicate isn't a node down, so the frame may go on the other connection. Otherwise node down has run or will run, and the caller takes the fact back and applies `noconnection` itself if it is still there. Step 3 checked the peer's incarnation instead, but `node_disconnect/1` and a dial again reach the same one, so a fact node down had already taken could still be sent, leaving the link or monitor on the peer alone (step 4's review).
- A link to a node that can't be reached gives the caller the exit signal `noconnection`, as Erlang's does: a caller that traps gets `exit(Pid, noconnection)`, and one that doesn't dies with it. Building this showed that an actor's exit signal to itself, on main too, took effect only at its next wait, so one whose goal ended first ended as `true`, `actor_exit(Self, kill)` included. The death path now takes a recorded exit reason over a normal end, as Erlang does, and the fix is on main as well.
- The reader's versions are `'$actor_link_from'/2` and `'$actor_monitor_from'/3`, which record before they check, as `actor_link/1` does, and fail with nothing left if the target has gone; `'$actor_link_exit'/3` and `'$actor_down'/3`, which act only if the link or watch is still there; and `'$actor_node_facts'/3`, which node down calls under the `'$webnodes'` lock in the same step that takes the connection. A watch of another node's actor is taken by retracting its `'$actor_watch'/3` first, wherever it is taken, so a `down` and a node down racing tell the watcher once; the local paths, unchanged, retract `'$actor_monitor'/3` first.

### Node down, as Erlang

When a connection ends:

- each local actor linked to an actor on that node gets the exit signal `noconnection`, and dies unless it traps;
- each monitor a local actor holds on a Pid there answers `down(Ref, Pid, noconnection)`;
- links and monitors held from there on local actors are dropped;
- each `node_monitor/1` holder gets `nodedown(Node)`;
- each caller waiting on a spawn or `whereis` there gets an error (built in step 5: node down takes its `pending/4` in the same locked step).

These are found by scanning `'$actor_link'(L, _@Node)`, `'$actor_monitor'(_@Node, Ref, W)` and `'$actor_monitor'(L, Ref, _@Node)`. As built in step 4 they are taken under the `'$webnodes'` lock in the same step as the connection, for the end of a connection, a replace, `node_disconnect/1` and each connection at `node_stop/0`, and the signals and `down` messages go after the lock. That takes time in proportion to the facts, which is fine for a rare event. Messages in flight are lost, and a later send connects again.

## Settled from the sketch's "To settle"

- **`@`**: probed and decided as in Pids.
- **The atom table**: only functor names need be interned, so a peer's plain atoms should cost nothing, but each new functor name in its messages stays for good, unlike Erlang, where every atom does. It was a trusted cluster either way when written; restricted and sandboxed peers came later. Since 5ebd9110 (2026-12-13) an atom read at run time that the table doesn't have stays text, so a peer's plain atoms, the incarnations and nonces of each handshake among them, go when the term does; variable and functor names are still interned. An HTTP header name the table doesn't have comes as `header(Name, Value)`, in a request and in a reply, for the same reason.
- **A node name on the command line**: not in a first version, as a first directive does it.
- **`from(Pid)` and remote senders**: the C filter sees the reader as the sender, and a task id can't hold a remote Pid. A first version raises `domain_error(local_actor, Pid)` rather than wait for ever (Decisions, 5). Carrying the remote sender would need a new field in the C message.
- **`max_message_size` between nodes**: a `node_start/1` option, 16 MB by default as the library has it, applying during the handshake too. Remember the 7× for strings. Each node tells the other its limit in the handshake, and the sender raises for a message too big, so 1009 and the node down it means come only from a peer that ignores this.
- **Two nodes connecting at once**: decided by the connection rule.

## Decisions

Six questions the design left open, settled on 2026-12-13 with the recommendation each time. Each keeps the options it had, for a later review.

1. **The default cookie.**
   - Options: read a cookie file and create it, random and readable only by the user, if it's missing, as Erlang does with `~/.erlang.cookie`; or require `cookie(C)`.
   - Decided: `cookie(C)` is required. Without it `node_start/1` raises `existence_error(option, cookie)`.
   - Why: a library writes no files.
2. **The default port.**
   - Options: a fixed default (the sketch's 3060 was only an example); or require one.
   - Decided: `port(P)` is required unless `name(URL)` gives one; without either, `existence_error(option, port)`. With both, `port(P)` is where the node listens and the name's port is what others dial, so a node behind a proxy can give two.
   - Why: no port is set aside for tpl nodes, so any default would be arbitrary.
3. **A remote spawn to an unreachable node.**
   - Options: raise `existence_error(node, N)`; or return a Pid that is told `noconnection` (an exit if linked, a `down` if monitored), as Erlang does.
   - Decided: raise.
   - Why: `actor_spawn/3` raises for anything else that stops a spawn, and the Pid would name an actor that never existed.
4. **A size limit after the handshake.**
   - Options: a small `'$ws_set_max'/2` in C, so a node keeps a small limit until the handshake and then lifts it, and nodes that passed it can be unlimited, as in Erlang; or one limit for both, with `infinite` refused.
   - Decided: one limit, and no C change.
   - Why: the C stays at the two values, and the 16 MB default can be raised with `max_message_size(Bytes)`. So that the setter could come later without a new dialect, the handshake's reader takes `infinite` as a peer's limit from the start.
5. **`from(Pid)` naming a remote actor.**
   - Options: raise `domain_error(local_actor, Pid)`; or add a field to the C message for a remote sender, so `actor_recv/2` can match it.
   - Decided: the error.
   - Why: no C change in a first version, and an error rather than a wait that never ends. A program that needs a remote sender puts it in the message, as Erlang programs do.
6. **Cyclic terms in local sends.**
   - Options: refuse them locally too, so a send behaves the same wherever its target is; or keep taking them, as `task_send/2` copies them.
   - Decided: keep taking them. A cyclic message works locally and raises `type_error(acyclic_term, T)` across nodes, and the docs say so.
   - Why, measured: `acyclic_term/1` costs nothing on a term whose cells are all ground (a flag on the term), but walks any other in full. On a message holding a list built at run time, it took 1.2 µs for 100 elements, against 3.3 µs for `copy_term/2`, and 116 µs for 10,000, against 300 µs. So a check on every local send would add about 40% to the copy a send already makes.

## Co-existing with Web Prolog

Web Prolog compatibility is neither a goal of a first version nor ruled out, and nothing above closes it off:

- The dialect writes and reads the terms and says what `X@Node` means on its node. The URL signed in the handshake, `link_exit`, `exit` and `kill`, and the `~k` encoding all belong to `tpl-node` alone.
- One process can hold both layers. Web Prolog's predicates (`spawn`, `!`, `receive`, `self`) don't clash with `actor_*` and `node_*`, and both can serve from one `http_server/2` at different paths.
- A connecting node offers the subprotocols it speaks, and the far node takes the first it also speaks; the connection records which.
- An adapter for Web Prolog's dialect would translate what is mechanical: `down/3`'s argument order, `noproc` for `no_process`, `noconnection` for `connection_closed`. Links only approximate. Trapping exits across the boundary is not the same, and the differences would be documented.
- What would close the door, and is avoided: a Pid shape other than `Id@URL`, a wire with no version, one meaning of `X@Node` for every node, and an encoding built into `actors.pl`.
- If both sides later agree a shared protocol, it becomes a dialect of its own, offered next to `tpl-node`'s versions, and older nodes keep working. `tpl-node.2` is the next version of tpl's own dialect (Closing the gaps, 3).

Web Prolog's wire format hasn't been read for this design, so how hard an adapter would be is still unknown.

## Changes by file

- `library/actors/webnodes.pl`: new. Server, registry, dial, reader, writer, handshake, dialect and node-down, perhaps 700 lines.
- `library/actors.pl`: the Pid rule's sites and the remote branches, perhaps 150 lines.
- `library/gen_server.pl`, `library/gen_statem.pl`: two places each (Pids), and the stop's target resolved with `'$actor_target'/3`, so a remote server can be stopped (step 4).
- `library/http/thread_httpd.pl`: `started(Goal)`, given the bound port for `port(0)` too, and a connection that ends before any request closed quietly.
- `src/bif_tasks.c`: the C above, about 40 lines.
- `src/bif_predicates.c`: `'$byte_length'/2`.
- `src/tpl_features.h`: `TPL_FEATURE_NODES` (C, Builds without nodes), with `#if`s in the files it touches.
- `src/library.c` and `GNUmakefile`: embed `library/actors/webnodes.pl` (key `webnodes`). Bare metal embeds only the libraries named in its `EMBED_LIBS`, so it stays out there, as `library(http/websocket)` does.
- `.github/workflows/build.yaml`: run `tests/misc/nodes.sh` by name on Linux and macOS, as the TLS tests are run, in the Native job.
- README: the Nodes section under Actors, its library-list entry and a features line. No `help/1` entries, so no reference-table rows. `site/src/remark-try-it.mjs` keeps `node_*` goals out of the playground, as tpl.wasm has no threads.
- `tests/misc/nodes.sh` and its `.expected`, on ports 3461-3464, with each node's program in `tests/misc/nodes/` (`main.pl`, `peer.pl`, `lifecycle.pl`), a folder `make misc` passes over.
- `tests/misc/nodes_handshake.pl` and its `.expected`, step 2's test, on port 3461.
- `tests/misc/nodes_dial_timeout.pl` and its `.expected`, on ports 3730-3732: `actor_call/4`'s timeout covers its dial.
- `tests/misc/nodes_alias_dials.sh`, `tests/misc/nodes/alias_main.pl` and its `.expected`, on ports 3733-3736: two dials at once by two URLs of one peer, one held back by a proxy, leave one connection and no node down, and where the peer refuses the first, the second goes on.
- `tests/misc/nodes_pg_swap.pl` and its `.expected`, on port 3468: a member changing its card 1000 times while another thread looks at the group, which it never finds empty.
- `tests/misc/nodes_wss.sh`, `tests/misc/nodes/wss_main.pl` and its `.expected`, on ports 3451-3455, with `peer_wss/2` in `peer.pl`: the node layer over `wss://` (Testing).
- `tests/misc/nodes_proxy.sh`, `tests/misc/nodes/proxy_main.pl` and its `.expected`, on ports 3456-3458, with `peer_behind/4` in `peer.pl`: nodes through nginx (Testing). Not in CI.
- Closing the gaps: `library/llm.pl` for the tool loop; `library/mcp.pl`, new, embedded as `mcp`; `src/compile.c` and `src/bif_control.c`, so `call(M:G, A...)` keeps its extra arguments when G is unbound at compile time or `M:G` is nested, as a tool's goal is called; and the tests each item names, run by name in CI.

## Testing

`tests/misc/nodes.sh` starts a second tpl node in the background on localhost and drives it from the first. CI never runs `make misc`; it runs only three TLS tests by name (`.github/workflows/build.yaml:171`). So the node test is added there by name too, or it would run only on a developer's machine. It keeps its files in the current directory. In a build without threads it prints the expected lines unchanged, as the thread tests do. It runs over `ws://` only; the `wss://` runs below used copies of its files. `tests/misc/nodes_wss.sh`, added on 2026-12-18, is a smaller run over `wss://` in CI, with tests/misc's certificate named by `SSL_CERT_FILE`: sends both ways and one of 60,000 bytes, calls both ways, a remote spawn, a node dialling A's TLS server trusting the certificate and one not trusting it (`certificate_verify_failed`), a wrong cookie, and the peer killed. With the dial's certificate check turned off, the untrusted dial gets through and the test fails.

`tests/misc/nodes_proxy.sh`, added on 2026-12-18, puts nginx in front of B: B listens at `127.0.0.1:3456/node` and is named `ws://127.0.0.1:3457/b/node`, which nginx serves by passing `/b/node` on to `/node`, with the upgrade headers, `X-Forwarded-For` and a 4 s idle limit. It runs only where nginx is installed, so not in CI, and prints the expected lines elsewhere. It checks sends both ways and one of 60,000 bytes, calls both ways, and a remote spawn, all through nginx. It also checks:
- 10 s with nothing to send, kept open by `tick(2)`;
- a dial to B's own address, one of its URLs, which keeps the one connection;
- a browser's upgrade through nginx, still refused 403 for its `Origin`;
- nginx stopped, which is a node down, and started again, which the next send dials through.

With `tick(30)` on both nodes, nginx closes the idle connection, and with nginx not started again, the redial times out; each fails the test.

`nodes.sh` covers:

- **Messages:** sends and `actor_call/3` both ways; `Name@Node` sends and `actor_whereis/2`; a cyclic message refused; a message over the peer's limit raised at the sender, with the connection kept; heavy traffic both ways for longer than `tick(2)`.
- **Spawns:** a remote spawn with `link(true)` and with `monitor(Ref)`; a spawned actor that sends at once, whose reply arrives first; a spawned actor killed before its first act, whose reply still arrives first; a caller that dies during the spawn, whose child gets `abandoned`.
- **Links and monitors:** a monitor answering `noproc`, and a remote link to a dead actor delivering `noproc`; `actor_unlink/1` and `actor_demonitor/1` while a signal is in flight; supervisor shutdown of a remote child (`kill`).
- **Handshake:** a wrong cookie; a peer whose limit is `infinite`; a nonce sent back on a second connection; a `reply` naming another node's URL (1008); a subprotocol mismatch; an `Origin` header (403).
- **Connections:** the peer killed (`nodedown`, `noconnection`); the peer stopped with SIGSTOP (down after about `Tick`); the peer restarted under its name (old links told, new connection kept); both nodes dialling each other at once (one connection, no node down); a dial by `localhost` (Pids carry the canonical name); a dial by `ws://HAL:Port/node/` (normalised); a remote actor looping without yielding for longer than `tick(2)` (no node down); a silent TCP connection to the server (another node still connects within 5 s); 17 handshakes at once (503).
- **Pids and lifecycle:** `node_start/1` with no cookie, and with no port; the first `node_start/1` refused after an actor was spawned; a cyclic message sent locally once a node is up; `node_stop/0` and then `node_start/1` with the same name while actors run; `gen_server_stop/3`, `supervisor_terminate_child/2` and `actor_call/3` with `Id@Self` locally.

As built in step 3, with sends only, it covers: sends both ways by name and by Pid, and to nobody (dropped); a cyclic message refused, and taken locally; a message over B's limit raised at the sender, the connection kept; heavy traffic both ways for 3 s with `tick(2)`; an actor on B looping without yielding for 3 s; a remote timer, and a cyclic one refused; `node_disconnect/1` and a send that connects again; a wrong cookie (`node_connect/1`'s error, `nodedown` at once, a send dropped); 16 handshakes held and the 17th upgrade answered 503, then 101 once they close; a silent TCP connection to B's server, with a node still connecting; `node_stop/0` and `node_start/1` again under the node's name, with an actor alive and its Pid kept, a send while stopped dropped, and another name refused; B stopped with SIGSTOP, taken as down after about the tick; and B killed. In processes of their own: `node_start/1`'s option errors, the calls that need a node before one starts, the default name, a second start, a restart and `node_stop/0` twice; and the first start refused after a spawn. Step 3's review added: sends to this node by `localhost` and by its name unnormalised, taken here; both nodes dialling each other at once, each with `node_monitor/1`, three times (one connection, no node down on either side); a URL that last reached another node, dialled once and then known; handshake slots never given back, taken back; `'$node_io'` ended and started again by the next connection; D, with `tick(30)`, kept up by A with `tick(2)`; and in processes of their own, `ssl(none)` refused, the path taken from the name, and two starts at once under one name. `tests/misc/http_server_timeout.pl` checks `started(Goal)`'s port for `port(0)` and `Host:0`. Each fault's check fails on the build before the review. Step 4 added, with Pids printed as `pid@Node` as task ids vary: calls both ways, by Pid and by name, and to a callee that ignores the call (timeout), dies during it, has gone, or is a name nobody holds; monitors of B's actors, with the reason and the Pid in the `down`, one already gone (`noproc`), `nobody@B` (its `down` naming it), a demonitor before the death, and a kill through a trap; links heard by an actor that traps and fatal to one that doesn't, to an actor already gone (`noproc`), an unlink before the death, and a normal end; exit signals by Pid and by name, a normal one ignored, and a cyclic or too big reason refused; B's actor linked to and monitoring one of A's, told its reason, a cyclic ball cut by `throw/1`, and `too_big`; `node_disconnect/1` and B killed, giving `noconnection` to links and monitors on both sides; a link and a monitor to C, which refuses the handshake; a monitor and an exit by one of A's own URLs; and no remote link, watch or monitor fact left on A or B. Step 4's review added: a frame recorded before a node down not sent once the node is dialled again, and one recorded after sent; and an `exit` and a `kill` from B with an unbound reason, ignored. The unlink check waits for the unlink rather than a fixed 0.2 s. It ran clean six times in a row here, about 37 s each. Step 5 added: a spawn on B whose child sends at once; one with `link(true)` whose child ends at once, heard through the link, and one with `monitor(Ref)`; `name(N)`, `trap_exit(true)` and `thread(true)` applied on B, and the thread actor killed from A; a name already held there, a goal B doesn't have, a cyclic goal, one too big for B, C unreachable, and `node(Self)`, which spawns here; `actor_whereis/2` for an actor of B, a name nobody holds, this node's own, and C; a link by name heard as the Pid's, a name nobody holds, and an unlink by name; a child killed before its first act, whose reply still comes ahead of the link's `killed`; a caller killed while its spawn waits behind B's busy `'$node'` thread, whose child, trapping, is told `abandoned`; a node down while a spawn waits, raised at the caller with no child made on B; and a supervisor with a child on B, restarted there and shut down with it. A wait in the main query is a receive with a time limit, as `sleep/1` there doesn't run its thread's tasks. With the node-down check at the spawner taken out, B makes the child, and with the death path's reply taken out, neither the reply nor the exit comes. Step 5's review added: a goal that is a number and one that is a variable, each dying on B as it would here; the child killed before its first act telling its monitor too; a reply carrying a node down count gone by, not sent; and a caller whose wait for a spawn is cut short by `call_with_time_limit/2`, which lives on with no link and no reply while its child is told `abandoned`. B's `'$node'` thread is held busy till A releases it rather than for 1.5 s, and the waits for a pending spawn and for a supervisor's restart poll rather than sleeping a fixed time. Step 6 added: an alias dial while connected by this node's own dial, which records the alias with no node down on either side, and the rule for an accepted connection whose peer's other one this node dialled, called directly, giving `replaced` when that one was registered before the handshake began and `duplicate` after. Step 6's review added: a dial that stops on a handshake acked but not yet registered, woken by its registration; and the check of a URL over the connection, `yes` for an alias of B's and `not_this_node` for another URL, as when B's `challenge` is replayed, with no alias recorded. The rest of the list waits for the steps that build it.

Step 2's `tests/misc/nodes_handshake.pl` runs the dialect and the handshake in one process, over loopback against its own server:
- URL normalisation, a node's own URLs and `'$byte_length'/2`;
- a handshake both ways, then terms through an echo: the round-trip set, a cyclic term refused and the connection kept, a frame of exactly the peer's limit taken and one byte more refused at the sender, and a peer whose limit is `infinite`;
- a wrong cookie, a relay passing a challenge on and the answer back, a node's own challenge reflected to it, a bad `ack`, a term out of order, a subprotocol mismatch (400), an `Origin` header (403), and a server that agreed no subprotocol (1002);
- dials refused before a handshake: a URL that isn't `ws://`, one that isn't text, and a port nothing listens on;
- what a bare WebSocket gets for each message sent in place of a reply: a binary frame, a ping and a close (none answered), a syntax error, two terms, another functor, a nested compound, a character code, a bad field, and a frame over 4096 bytes;
- the deadline, cut to 1 s through the dynamic `handshake_seconds/1`: a peer that sends nothing, and one that sends a frame a byte at a time.

Elsewhere:

- `make test` and `make misc` unchanged before any node starts.
- skynet's time unchanged, for the C flag.
- ASan on the new test.
- Windows in the VM, as Windows CI never runs misc.
  - Run on 2026-12-14 at `b59384c3`, with an x64 `tpl.exe` built without TLS and emulated in the ARM VM.
  - Set-up:
    - B, C and D ran in the VM, and `main.pl` drove them from the Mac.
    - ssh tunnels (3462-3464 to the VM, 3461 back) kept their `127.0.0.1` names.
    - The tests' SIGSTOP, SIGCONT and SIGKILL became `NtSuspendProcess`, `NtResumeProcess` and `Stop-Process`.
  - 148 of 149 lines matched.
    - `items_counted` timed out. All 149,366 items arrived, in order, but counting took 12.6 s against the test's 5 s, at the VM's speed.
    - The lifecycle goals pass there given `halt`, as tpl on Windows doesn't leave the toplevel at the end of a `NUL` stdin.
  - Over `wss://`, also on 2026-12-14:
    - Build: CI's native `tpl-Windows-ARM64` from `b59384c3`, with OpenSSL, run beside its DLLs.
    - Set-up: the same tunnels, so every node is at `127.0.0.1` or `localhost`. So `tests/misc/tls_socket_cert.pem` served both sides, and `SSL_CERT_FILE` named it.
    - The copies:
      - every URL became `wss://`;
      - each `node_start/1` got `ssl([certificate_file(F), key_file(K)])`;
      - the raw-upgrade and port checks opened TLS sockets.
    - 149 of 149 lines matched, in 46.6 s. Run natively, `items_counted` was in time.
    - In the VM, a dial without `SSL_CERT_FILE` fails with `ssl_error(certificate_verify_failed, '127.0.0.1':3464)`.
- Two machines on a real network: the Mac and a Raspberry Pi 4 on Linux.
  - Run on 2026-12-14. The Pi ran Raspberry Pi OS (Debian 13) and CI's `tpl-Linux-ARM64` from `b59384c3`.
  - Set-up:
    - B, C and D ran on the Pi, and `main.pl` drove them from the Mac over a direct cable: A at `ws://192.168.50.1:3461/node`, the peers at `ws://192.168.50.2:3462-3464/node`.
    - The test files were copied with those addresses, and no tunnels were used.
    - B's Wi-Fi URL, `ws://192.168.1.121:3462/node`, was given as its alias. It stood in for the `localhost` URL the alias tests dial, so they reached B by a second real route.
    - SIGSTOP, SIGCONT and SIGKILL went to B over ssh.
  - 149 of 149 lines matched, twice, in about 37 s each.
  - The Mac's firewall was on and let the Pi dial a node there.
  - Over `wss://` the same day:
    - A throwaway test CA signed a certificate for each side's addresses, two for the Pi and one for the Mac.
    - Each node got `ssl([certificate_file(F), key_file(K)])`.
    - Nodes check a peer's certificate against OpenSSL's default store, so each side ran with `SSL_CERT_FILE` naming the test CA. The client checks an IP host against the certificate's IP names.
    - Every node URL in the copies became `wss://`, A's own `localhost` forms included, as a node's own URLs take its scheme.
    - The raw-upgrade checks opened TLS sockets (`ssl(true)`, `cacert(CA)`). The silent connection stayed plain TCP.
    - 149 of 149 lines matched, in 37.5 s.
    - Without the test CA, a dial fails with `ssl_error(certificate_verify_failed, '192.168.50.2':3464)`.

## Order of work

Each step can be tested alone:

1. The C values and the Pid rule in `actors.pl`, `gen_server.pl` and `gen_statem.pl`. A sundry test sets `'$node_name'/1` directly, with no network, and checks supervisors, `gen_server_stop/3` and `actor_call/3` with `Id@Self`. Check skynet.
2. The dialect's writer and reader, and the handshake as predicates, tested in one process over a loopback WebSocket.
3. `node_start/1`, `node_stop/0`, the registry, dial, reader, the `'$node_io'` writers, ticks and node down, with sends only. Built; the TCP connect and a TLS handshake have a time limit since main's 7315aed4 (First use).
4. Links, monitors, exits and kills across nodes, then `actor_call/3`. Built.
5. Remote spawn, `whereis` and `Name@Node`. Built.
6. The connection rule (restarts, dialling at once) and aliases. Built.
7. Docs, README, `help/1`, the reference table, the `wss://` run and the Windows VM. Done: the runs, the VM's over `ws://` and `wss://` and two machines' over both (Testing), and the README's *Nodes* section. `help/1` entries, and so the reference table's rows, were decided against.
