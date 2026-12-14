# An A2A bridge for Trealla Web Actors

A draft, 2026-12-15. Nothing in it is built. It fills in the A2A half of gap 4, *Bridges to other agent systems*, in `docs/web-actors.md`. The MCP half is built as `library(mcp)`.

It was written against A2A 1.0.0, as published at a2a-protocol.org on the day. Points the spec leaves unclear are listed at the end.

## A2A in brief

### What it is

- A2A (Agent2Agent) is an open protocol for one agent to hand work to another. Either side can be built on any framework, and neither sees the other's prompts, tools or memory.
- Google started it in 2025 and gave it to the Linux Foundation. It is now part of the Agentic AI Foundation, under the Apache 2.0 licence. Version 1.0.0 follows 0.3.0, 0.2.6 and 0.1.0.
- **Relation to MCP.** MCP connects an agent to tools and data. A2A connects agents to each other. They are complementary: an A2A agent may use MCP inside.
  - An MCP tool is a typed function: a name, a JSON Schema for its arguments and one result.
  - An A2A agent is a peer that takes messages and runs tasks. Those tasks can take minutes, ask questions back, stream partial results and be cancelled.
- **Is it SOAP rebranded?** Partly.
  - The Agent Card plays WSDL's role, and the JSON-RPC envelope plays SOAP's.
  - But a card mostly describes skills in prose, for another model to read when deciding whom to ask, not as typed operations.
  - And the unit of work is a task with a lifecycle, not a single call.

### Bindings

- **Three standard bindings carry the same operations**, each named in an Agent Card by its `protocolBinding` string:
  - JSON-RPC 2.0 over HTTP(S): `JSONRPC`;
  - gRPC: `GRPC`, defined by `a2a.proto`, which is the normative source;
  - HTTP+JSON, a REST style: `HTTP+JSON`.
- **Choosing one.** An agent must declare every binding it supports, and all of them must behave alike. A client takes the first declared binding it supports. The spec makes no single binding mandatory.
- **Streaming** is Server-Sent Events (`text/event-stream`) in the two HTTP bindings.
- **Version header.** A client sends `A2A-Version: 1.0`, Major.Minor only. An empty header means 0.3. An agent answers a version it doesn't support with `VersionNotSupportedError`.
  - An agent may serve several versions, one per interface entry in its card.
  - So a 1.0-only agent refuses 0.3 clients that send no header, which is most of them today.

### The Agent Card

- **Where it lives.** It is served at `https://{domain}/.well-known/agent-card.json`. Registries and plain configuration are allowed too. The server should send `Cache-Control` and an `ETag`.
- **Required fields:**
  - `name`, `description` and `version`;
  - `supportedInterfaces`: entries of `url`, `protocolBinding` and `protocolVersion`, and an optional `tenant`;
  - `capabilities`;
  - `defaultInputModes` and `defaultOutputModes`, as media types;
  - `skills`.
- **Optional fields:**
  - `provider` (`organization`, `url`), `documentationUrl` and `iconUrl`;
  - `securitySchemes` and `securityRequirements`;
  - `signatures`.
- **Capabilities** are all optional: `streaming`, `pushNotifications`, `extensions` and `extendedAgentCard`.
- **A skill** has `id`, `name`, `description` and `tags`, all required. Its `examples`, `inputModes`, `outputModes` and `securityRequirements` are optional.
  - There is no input schema: a skill is described, not typed.
- **Extended card.** An agent may give an authenticated caller a fuller card through `GetExtendedAgentCard`.
- **Signed cards** are JWS (RFC 7515) signatures in `signatures`, each with a `protected` header and a `signature`.
  - The protected header names `alg` (the spec's example is ES256) and `kid`, and may give `jku` for the key set.
  - The payload is the card without `signatures`, made canonical by JCS (RFC 8785) after dropping fields at their default values.
  - A client should verify at least one signature. Several signatures allow a key to be rotated.

### Messages, tasks and artifacts

- **A Message** has `messageId`, `role` and `parts`, all required.
  - `role` is `ROLE_USER` or `ROLE_AGENT`.
  - Optional: `contextId`, `taskId`, `referenceTaskIds`, `metadata` and `extensions`.
- **A Part** holds exactly one of these:
  - `text`, a string, as in `{"text": "hi"}`;
  - `raw`, bytes as base64;
  - `url`, a file by reference;
  - `data`, any JSON value.

  It may also have `mediaType`, `filename` and `metadata`. In 0.3 these were three kinds of part told apart by a `kind` field.
- **A Task** has `id` (made by the server) and `status`, both required. Its `contextId`, `artifacts`, `history` and `metadata` are optional.
- **A status** is `state`, an optional `message` and a `timestamp` (ISO 8601 UTC, in milliseconds).
- **States** fall into three kinds:

| State | Kind |
|---|---|
| `TASK_STATE_SUBMITTED`, `TASK_STATE_WORKING` | running |
| `TASK_STATE_INPUT_REQUIRED`, `TASK_STATE_AUTH_REQUIRED` | interrupted: the agent waits for the client |
| `TASK_STATE_COMPLETED`, `TASK_STATE_FAILED`, `TASK_STATE_CANCELED`, `TASK_STATE_REJECTED` | terminal |

- **An Artifact** is a task's output, apart from its conversation. It has `artifactId` and `parts` (at least one), and optionally `name`, `description` and `metadata`.
- **A context** (`contextId`) groups the tasks and messages of one conversation.
  - The agent may make one when the client gives none, and then returns it.
  - A client continues a task by sending a message with that task's `taskId`. The agent infers the `contextId` from it, and refuses one that doesn't match.
  - A client can't choose the `taskId` of a new task.
  - A task in a terminal state takes no more messages (`UnsupportedOperationError`). One in another state may, at the agent's choice. `INPUT_REQUIRED` is the usual case.

### Operations

Names are 1.0's. The HTTP+JSON paths are given for the same operations.

| Operation | 0.3 name | HTTP+JSON | Does |
|---|---|---|---|
| `SendMessage` | `message/send` | `POST /message:send` | starts or continues a task; the result is `{"task": ...}` or `{"message": ...}` |
| `SendStreamingMessage` | `message/stream` | `POST /message:stream` | the same, as an SSE stream |
| `GetTask` | `tasks/get` | `GET /tasks/{id}` | a task's state, with `historyLength` |
| `ListTasks` | (new) | `GET /tasks` | filtered by context and state, paged by `pageToken` |
| `CancelTask` | `tasks/cancel` | `POST /tasks/{id}:cancel` | asks for cancellation |
| `SubscribeToTask` | `tasks/resubscribe` | `POST /tasks/{id}:subscribe` | a stream for an existing task, starting with the task |
| `Create/Get/List/DeleteTaskPushNotificationConfig` | `tasks/pushNotificationConfig/*` | `/tasks/{id}/pushNotificationConfigs` | webhooks |
| `GetExtendedAgentCard` | `agent/getAuthenticatedExtendedCard` | `GET /extendedAgentCard` | the card for an authenticated caller |

- **`SendMessage`'s configuration** includes:
  - `acceptedOutputModes`;
  - `historyLength`;
  - `taskPushNotificationConfig`;
  - `returnImmediately`. By default (false) the call waits until the task is terminal or interrupted.
- **A stream event** holds exactly one of these:
  - `task`;
  - `message`;
  - `statusUpdate` (`taskId`, `contextId`, `status`);
  - `artifactUpdate` (`taskId`, `contextId`, `artifact`, `append`, `lastChunk`).

  A task's stream starts with the task and closes when the task ends. Over JSON-RPC, each `data:` line is a JSON-RPC response with the request's `id`.
- **Push notifications.** The agent POSTs the same events, as `application/a2a+json`, to a client's webhook, with the credentials the client registered.
  - It should refuse private, loopback and link-local addresses.
  - It should retry with backoff.
- **Errors** are in the JSON-RPC range -32001 to -32099, each with a gRPC and an HTTP equivalent:

| Error | Code | Meaning |
|---|---|---|
| `TaskNotFoundError` | -32001 | no such task |
| `TaskNotCancelableError` | -32002 | the task can't be cancelled |
| `PushNotificationNotSupportedError` | -32003 | webhooks aren't supported |
| `UnsupportedOperationError` | -32004 | the operation isn't supported |
| `ContentTypeNotSupportedError` | -32005 | the content type isn't supported |
| `InvalidAgentResponseError` | -32006 | the agent's response is invalid |
| `ExtendedAgentCardNotConfiguredError` | -32007 | no extended card is set up |
| `ExtensionSupportRequiredError` | -32008 | the request needs an extension |
| `VersionNotSupportedError` | -32009 | the A2A version isn't supported |

  Each carries a `google.rpc.ErrorInfo` with a `reason` such as `TASK_NOT_FOUND` and the domain `a2a-protocol.org`.
- **Security.**
  - HTTPS is required in production.
  - A card's `securitySchemes` may name an API key, HTTP auth (such as bearer), OAuth2 (authorization code with PKCE, client credentials, device code), OpenID Connect or mTLS.
  - Every request is authenticated.
  - Results are scoped to the caller before any lookup could reveal that something exists.
  - `TASK_STATE_AUTH_REQUIRED` lets an agent ask for a credential obtained some other way.

## What the bridge does

It works in both directions. It is a gateway at the edge, as `library(mcp)` is, so the node wire (`tpl-node`) stays Prolog terms.

1. **Serving.** A Trealla agent becomes an A2A agent. Any A2A client can find it by its card and send it tasks: Google's ADK, other frameworks, or another Trealla node.
2. **Calling.** A remote A2A agent becomes something a Trealla agent can use: a proxy actor to `actor_call/3`, or a tool for `llm_agent/4`. A model in Trealla can then delegate to an agent built elsewhere.

### Serving: tasks are actors

Each task maps onto an actor:

| A2A | Trealla |
|---|---|
| a task | an actor spawned for it, running the agent's goal |
| `taskId` | an opaque random id (128 bits, hex), mapped to the Pid in a table |
| `contextId` | an id the bridge makes, or the client's; the actors of one context can share its history |
| `SendMessage`, new task | spawn the task actor, then wait for a terminal or interrupted state, or return at once with `returnImmediately` |
| `SendMessage` with a `taskId` | send the message to the task's actor, which is waiting in `actor_recv/1` |
| `TASK_STATE_WORKING` | the actor is running |
| `TASK_STATE_INPUT_REQUIRED` | the actor asked a question and waits for the reply |
| `TASK_STATE_COMPLETED` | the goal succeeded, with its final message |
| `TASK_STATE_FAILED` | the goal failed or raised, with the error as text |
| `TASK_STATE_CANCELED` | `CancelTask` sent `actor_exit/2`, and the actor ended |
| `TASK_STATE_REJECTED` | the agent refused the task before working on it |
| an artifact | a result the actor emitted while running |
| `GetTask`, `ListTasks` | read from the bridge's table, which outlives the actor |
| streaming | the actor's status and artifact events, written as SSE |

- **Where task state lives.** The bridge keeps the table, not the actor. The actor sends the bridge its state changes and artifacts, and the bridge monitors it, so a crash becomes `TASK_STATE_FAILED`.
  - Finished tasks stay, up to a count or an age, so `GetTask` can still answer after the actor has gone.
- **Why not the Pid as the task id?** A Pid names a node URL and an integer.
  - That leaks the cluster's layout.
  - It is guessable.
  - It would let a client address actors it was never given.
- **Where a task runs.** On a thread of the bridge's own by default. The agent's goal may spawn further actors with `node(N)` across the cluster, so one A2A endpoint can front a whole Web Actors cluster.

### Serving: what the agent writes

Two forms, both served by one predicate:

1. **Model plus tools, no code.** The agent is `llm_agent/4` with a tool list, the same list `mcp_serve/3` takes.
   - Each message's text parts become a user message.
   - The reply becomes the task's final message.
   - The model's tool calls run as in `llm_agent/4`.
   - Each tool can also appear as a skill on the card.
2. **A goal per task.** `call(Goal, Message)` runs in the task's actor, Message being the first message as a Prolog term. The goal uses a small set of calls into the bridge:
   - `a2a_status(Text)`: a working-state update with a message;
   - `a2a_artifact(Name, Parts)`: emit an artifact;
   - `a2a_ask(Text, Reply)`: move to `TASK_STATE_INPUT_REQUIRED` and wait for the client's next message;
   - the goal's success, with `a2a_reply(Parts)` called last, completes the task. Failure or an error fails it.

The proposed entry point mirrors `mcp_serve/3`:

	a2a_serve(http(Port), Agent, Options)

- **Agent** is `tools(Model, Tools)` for the first form, or `goal(Goal)` for the second.
- **Options** include:
  - `card(Card)`;
  - `path(Path)`, the JSON-RPC endpoint (`/a2a` by default);
  - `token(Token)`: as in `mcp_serve/3`, bind every address and require `Authorization: Bearer Token`. Without it, bind 127.0.0.1 only;
  - `ssl(SSL)` and `timeout(Secs)`;
  - `max_tasks(N)` and `keep(N, Secs)` for finished tasks.

### The card

The card is a Prolog term, made JSON when served:

	card(Name, Description, Version, Skills, Options)

- Each skill is `skill(Id, Name, Description, Tags, Examples)`.
- `supportedInterfaces` comes from the server's own URL and bindings.
- `capabilities` comes from what's built: `streaming` once SSE is.
- `securitySchemes` comes from `token(_)`, as an HTTP bearer scheme.
- **From tools.** With the `tools(...)` form, each tool can give a skill: its name as `id`, its description, and tags given in Options.
  - The tool's JSON Schema has no field to go in. Options: put it in the skill's description, or accept `data` parts that fit it and say so in the description.
- **From groups.** `docs/web-actors.md` (gap 2) has each group member carry a Card term, and says the bridge would publish it as an Agent Card. Two ways to do that:
  - Option: one gateway is one agent, its skills drawn from the members of chosen groups. A task is routed to a member by skill, through `actor_call/3`.
  - Option: one agent card per member, using A2A's `tenant` or a path per agent under one host.
  - The first fits how A2A clients find agents, one card per domain.

### Calling: remote agents as actors and tools

- `a2a_card(URL, Card)` fetches and checks a remote card, honouring its `ETag`.
- `a2a_send(URL, Message, Result, Options)` makes one blocking `SendMessage`. Result is `task(...)` or `message(...)`.
- `a2a_get/3` and `a2a_cancel/3` map onto `GetTask` and `CancelTask`.
- **As an actor:** `a2a_actor(URL, Pid)` spawns a proxy, and `actor_call(Pid, Text, Reply)` runs a task to its end. An `INPUT_REQUIRED` state comes back as `ask(Text)` for the caller to answer.
  - Remote A2A agents then join a Web Actors system like any other actor: monitored, linked, and found through groups.
- **As a tool:** `a2a_tool(URL, Tool)` builds a `tool(Name, Description, Schema, Goal)` from the remote card, with the schema `{"message": string}`. `llm_agent/4` can then delegate to it, and `mcp_serve/3` can offer it to an MCP host.

### Trust

- **A gateway is a trust boundary,** as `library(mcp)` is. Its clients get whatever its agent does, on trusted nodes.
- **What it binds.** It listens on loopback unless given a token. It wants HTTPS (`ssl(...)`) whenever it listens beyond loopback.
- **Task ids** are random and scoped to the caller. One token is one caller. Several tokens, `tokens([Token-Caller, ...])`, keep each caller's tasks apart, as the spec asks.
- **Origin.** Requests with an `Origin` header are refused unless listed, against DNS rebinding, as in `library(mcp)`.
- **Push notifications** let a client make the server POST to a URL of its choosing. That needs the spec's address checks, or the server becomes a way to reach internal hosts. They come last.
- **Other schemes.** OAuth2 and OpenID Connect are left to a reverse proxy in front, which the card can still declare.

## What Trealla has, and what it lacks

**Has:**
- `http_server/2`, and the JSON-RPC handling and `Origin` and token checks of `library(mcp)`;
- `library(json)`, and the schema checks and tool runner of `library(llm)`;
- actors, monitors, process groups and nodes;
- `uuid/1`, `crypto_n_random_bytes/2`, `sha_hash/3`, `hmac_sha/4`, `base64/3` and `get_time/1`.

**Lacks:**
1. **Streaming replies from `http_server/2`.** A handler's output is captured whole and sent with a `Content-Length` (`thread_httpd.pl`), so it can't stream SSE.
   - `http_switch_protocol/2` already hands a handler the raw connection after a 101.
   - A variant that answers 200 with given headers, then hands over the connection, would serve SSE in a few lines.
2. **Streaming reads in `http_open/3`.** A chunked body is read into memory whole before the caller sees it, so a client can't follow an SSE stream as it arrives.
   - A chunk-decoding stream would fix that.
   - Until then, the client side can call `SendMessage` with `returnImmediately` and poll `GetTask`.
3. **Public-key signatures for signed cards.** Trealla has hashes and HMACs but no ES256 or RSA signing. Options:
   - a C builtin over OpenSSL's EVP signing calls, in TLS builds only, named as SWI-Prolog's `library(crypto)` names them (`ecdsa_sign/4`);
   - the FFI to libcrypto;
   - sign the card outside tpl and serve it as given.
4. **Canonical JSON (JCS)** for signing: sorted keys and ECMAScript number formatting. A small predicate in Prolog.
5. **gRPC:** HTTP/2 and protobuf. Not planned; the two HTTP bindings cover clients that matter.

## Order of work

1. **The server, JSON-RPC binding.**
   - `SendMessage` (blocking and `returnImmediately`), `GetTask`, `ListTasks` and `CancelTask`;
   - the card at the well-known path;
   - bearer tokens;
   - both agent forms, with `a2a_ask/2` for multi-turn tasks.
   - Tested as `mcp_http.sh` is: a misc test posting JSON-RPC to a local server through `http_open/3`, with a stub model server for the `tools(...)` form as `llm_tools.pl` has.
2. **Streaming:** the 200-and-hand-over change to `thread_httpd`, then `SendStreamingMessage` and `SubscribeToTask`.
3. **The client side:** `a2a_card/2`, `a2a_send/4`, `a2a_actor/2` and `a2a_tool/2`, tested against the server of step 1.
4. **Later, each on its own:** the HTTP+JSON binding (the same handlers behind other paths), push notifications, the extended card, signed cards.

## Decisions

1. **Which versions.**
   - Option: 1.0 only, and say so: 0.3 clients without a version header get `VersionNotSupportedError`.
   - Option: also a 0.3 interface. It has other method names (`message/send`), `kind` fields, lower-case enums and other part shapes, so it is a second encoder and decoder, not aliases.
   - Suggested: 1.0 only at first.
2. **Binding first.**
   - Option: JSON-RPC, which reuses `library(mcp)`'s request handling.
   - Option: HTTP+JSON, which needs no envelope.
   - Suggested: JSON-RPC.
3. **One agent per gateway, or many.**
   - Option: one agent per gateway, its skills drawn from groups.
   - Option: an agent per tenant or path.
   - Suggested: one per gateway.
4. **Task state.**
   - Option: a table in the bridge, kept by events from the actor and its monitor.
   - Option: ask the actor each time, which fails once it has ended.
   - Suggested: the table.
5. **Finished tasks.**
   - Option: in memory, with a cap and an age.
   - Option: on disk, as SQLite, so they survive a restart.
   - Suggested: in memory first.
6. **Signed cards.** Leave them out of the first steps, and pick an option from *What Trealla lacks*, 3, when they're wanted.
7. **Where it lives.**
   - Option: a new `library(a2a)`, beside `library(mcp)` and on the same footing: it needs neither nodes nor actors' remote parts for a single-node agent.
   - Option: inside `library(actors/webnodes)`.
   - Suggested: `library(a2a)`.

## To confirm in the spec

- Whether any binding is mandatory. Section 5 says only that an agent declares what it supports.
- The JSON-RPC method string style. Section 9.1 says PascalCase, as in the table above, but one example in 9.3 uses `category/action`.
- How errors are encoded over HTTP+JSON: `google.rpc.Status` as JSON, which *What's new in v1* says, or `application/problem+json`, as one example in section 6 shows.
- Whether Task has an `extensions` field, which *What's new* lists and the task table in section 4 doesn't.
- Whether an artifact update has an `index` field, which some examples show and the table in section 4 doesn't.
- The release date of 1.0.0.
