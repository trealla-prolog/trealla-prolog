# An A2A bridge for Trealla Web Actors

A draft, 2026-12-15, revised the same day after a review, and as steps 1 and 2 were built. Its groundwork in `library(http)` is built, on main in v4.1.10 to v4.1.12, and so are the server and its streams, steps 1 and 2 of *Order of work*, on `nodes`. It fills in the A2A half of gap 4, *Bridges to other agent systems*, in `docs/web-actors.md`. The MCP half is built as `library(mcp)`.

It was written against A2A 1.0.0. That version was released on 2026-03-12, and 1.0.1 followed on 2026-05-26. The prose spec at a2a-protocol.org contradicts itself in places, so the wire format was checked against two other sources:
- `a2a.proto`, which the spec names as normative;
- the JSON-RPC code of the official Python SDK, a2a-python, as of its release 1.4.1, which speaks protocol 1.0.

*Spec points* at the end lists what those sources settled.

## A2A in brief

### What it is

- A2A (Agent2Agent) is an open protocol for one agent to hand work to another. Either side can be built on any framework, and neither sees the other's prompts, tools or memory.
- Google started it in 2025 and gave it to the Linux Foundation. It is now part of the Agentic AI Foundation, under the Apache 2.0 licence.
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
  - gRPC: `GRPC`, defined by `a2a.proto`;
  - HTTP+JSON, a REST style: `HTTP+JSON`.
- **Choosing one.** An agent must declare every binding it supports, and all of them must behave alike. A client takes the first declared binding it supports. The spec makes no single binding mandatory.
- **Streaming** is Server-Sent Events (`text/event-stream`) in the two HTTP bindings.
- **Version header.** A client sends `A2A-Version: 1.0`, Major.Minor only. An empty header means 0.3.
  - An agent answers a version it doesn't support with `VersionNotSupportedError`.
  - An agent may serve several versions, one per interface entry in its card.
- **What the Python SDK does with versions.**
  - Its clients send `A2A-Version: 1.0`, unless one is built by hand on a bare HTTP client.
  - Its server refuses a request with no header as 0.3, unless it was built with 0.3 compatibility, which is off by default.
- **0.3 and 1.0 differ throughout.** The method names, enum spellings, part shapes and card layout all changed. Serving 0.3 means a second encoder and decoder, not aliases.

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
- **Input modes.** A part whose media type the agent doesn't take gets `ContentTypeNotSupportedError`. The server here goes by the card's `defaultInputModes`, as the SDK's main branch does; see decision 26.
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

  The member present says which kind it is; there is no `kind` field, as there was in 0.3. A part may also have `mediaType`, `filename` and `metadata`.
- **A Task** has `id` (made by the server) and `status`, both required. Its `contextId`, `artifacts`, `history` and `metadata` are optional. The proto has no `extensions` on a task, though *What's new in v1* lists one.
- **A status** is `state`, an optional `message` and a `timestamp` (ISO 8601 UTC, in milliseconds).
- **States** fall into three kinds:

| State | Kind |
|---|---|
| `TASK_STATE_SUBMITTED`, `TASK_STATE_WORKING` | running |
| `TASK_STATE_INPUT_REQUIRED`, `TASK_STATE_AUTH_REQUIRED` | interrupted: the agent waits for the client |
| `TASK_STATE_COMPLETED`, `TASK_STATE_FAILED`, `TASK_STATE_CANCELED`, `TASK_STATE_REJECTED` | terminal |

- **An Artifact** is a task's output, apart from its conversation. It has `artifactId` and `parts` (at least one), and optionally `name`, `description`, `metadata` and `extensions`.
- **A context** (`contextId`) groups the tasks and messages of one conversation.
  - The agent may make one when the client gives none, and then returns it.
  - A client continues a task by sending a message with that task's `taskId`. The agent infers the `contextId` from it, and refuses one that doesn't match.
  - A client can't choose the `taskId` of a new task. A `taskId` naming no task gets `TaskNotFoundError`.
  - A task in a terminal state takes no more messages (`UnsupportedOperationError`). One in another state may, at the agent's choice. `INPUT_REQUIRED` is the usual case.
  - A follow-up to a finished task is therefore a new task in the same context, which may name the old one in `referenceTaskIds`.

### Operations

Names are 1.0's, and over JSON-RPC they are the `method` strings exactly. The HTTP+JSON paths are given for the same operations.

| Operation | 0.3 name | HTTP+JSON | Does |
|---|---|---|---|
| `SendMessage` | `message/send` | `POST /message:send` | starts or continues a task; the result is `{"task": ...}` or `{"message": ...}` |
| `SendStreamingMessage` | `message/stream` | `POST /message:stream` | the same, as an SSE stream |
| `GetTask` | `tasks/get` | `GET /tasks/{id}` | a task, with `historyLength` |
| `ListTasks` | (new) | `GET /tasks` | `{tasks, nextPageToken, pageSize, totalSize}`, filtered by context and state |
| `CancelTask` | `tasks/cancel` | `POST /tasks/{id}:cancel` | asks for cancellation; the result is the task |
| `SubscribeToTask` | `tasks/resubscribe` | `GET /tasks/{id}:subscribe`; the SDK's client POSTs, and its server takes both | a stream for an existing task, starting with the task |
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
  - `artifactUpdate` (`taskId`, `contextId`, `artifact`, `append`, `lastChunk`). There is no index: a client matches chunks by `artifactId`.

  A task's stream starts with the task and closes when the task ends; closing is the only end marker, as 1.0 dropped 0.3's `final` flag. The Python SDK's server closes one when its task asks for input as well.
  - Over JSON-RPC each `data:` line is a whole JSON-RPC response with the request's `id`, its `result` the event.
  - An error before the first event is a plain JSON-RPC response. One during a stream goes as an SSE event named `error`, holding a JSON-RPC error.
- **Push notifications.** The agent POSTs the same events, as `application/a2a+json`, to a client's webhook, with the credentials the client registered.
  - It should refuse private, loopback and link-local addresses.
  - It should retry with backoff.
- **Errors** are in the JSON-RPC range -32001 to -32099, each with a gRPC and an HTTP equivalent:

| Error | Code | Reason |
|---|---|---|
| `TaskNotFoundError` | -32001 | `TASK_NOT_FOUND` |
| `TaskNotCancelableError` | -32002 | `TASK_NOT_CANCELABLE` |
| `PushNotificationNotSupportedError` | -32003 | `PUSH_NOTIFICATION_NOT_SUPPORTED` |
| `UnsupportedOperationError` | -32004 | `UNSUPPORTED_OPERATION` |
| `ContentTypeNotSupportedError` | -32005 | `CONTENT_TYPE_NOT_SUPPORTED` |
| `InvalidAgentResponseError` | -32006 | `INVALID_AGENT_RESPONSE` |
| `ExtendedAgentCardNotConfiguredError` | -32007 | `EXTENDED_AGENT_CARD_NOT_CONFIGURED` |
| `ExtensionSupportRequiredError` | -32008 | `EXTENSION_SUPPORT_REQUIRED` |
| `VersionNotSupportedError` | -32009 | `VERSION_NOT_SUPPORTED` |

  - JSON-RPC's own codes (-32700, -32600, -32601, -32602 and -32603) keep their meanings.
  - An error's `data` is a list holding a `google.rpc.ErrorInfo`: `{"@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": ..., "domain": "a2a-protocol.org", "metadata": {...}}`.
  - A JSON-RPC error goes back with HTTP status 200.
  - The reasons for -32003 and -32005 to -32008 follow the pattern of the others; the SDK's table wasn't read for them.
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
| `contextId` | an id the bridge makes, or the client's; the bridge keeps the context's history (*Conversations*) |
| `SendMessage`, new task | spawn the task actor, then wait for a terminal or interrupted state, or return at once with `returnImmediately` |
| `SendMessage` with a `taskId` | send the message to the task's actor, which is waiting in `a2a_ask/2` |
| `TASK_STATE_WORKING` | the actor is running |
| `TASK_STATE_INPUT_REQUIRED` | the actor asked a question and waits for the reply |
| `TASK_STATE_COMPLETED` | the goal succeeded, with its final message |
| `TASK_STATE_FAILED` | the goal failed or raised, or no reply came in time |
| `TASK_STATE_CANCELED` | `CancelTask` ended the actor (*Cancelling*) |
| `TASK_STATE_REJECTED` | the goal called `a2a_reject/1` |
| an artifact | a result the actor emitted while running |
| `GetTask`, `ListTasks` | read from the bridge's table, which outlives the actor |
| streaming | the actor's status and artifact events, written as SSE |

- **Where task state lives.** A bridge actor keeps the table, not the task actors.
  - Each task actor sends the bridge its state changes and artifacts.
  - The bridge monitors each task actor, so a crash becomes `TASK_STATE_FAILED`.
  - Finished tasks stay, up to a count or an age, so `GetTask` can still answer after the actor has gone. Asking the actor instead would fail once it had ended.
- **Why not the Pid as the task id?** A Pid names a node URL and an integer.
  - That leaks the cluster's layout.
  - It is guessable.
  - It would let a client address actors it was never given.
- **The goal may reach further.** It may spawn further actors with `node(N)` across the cluster, so one A2A endpoint can front a whole Web Actors cluster.

### Threads and requests

**What's there now:**
- **`http_server/2` serves one request at a time,** unless a handler moves it to a thread of its own with `http_spawn/2`, or is registered with the handler option `spawn(Options)`. Both are SWI-Prolog's, built in v4.1.10.
  - The server's `max_spawned(N)` option, 100 unless given, caps such requests. One more gets 503 with `Retry-After: 1`, and up to 1 MB of its body is read and dropped, on a thread of its own and for 5 seconds at most.
  - `http_spawn/2`'s `pool(Pool)` counts a request among Pool's, each pool having `max_spawned(N)` of its own.
  - `http_stream_reply(:Goal, +Options)` replies 200 at once, with `Connection: close` and no `Content-Length`, then calls `call(Goal, Out)` on the connection. Inside an `http_spawn/2` goal it streams from that thread. A client hanging up ends Goal quietly.
  - `workers(N)` is still accepted and ignored.
- **Actors share their thread.** They are tasks by default, sharing a thread cooperatively. A thread blocked in an accept, in `thread_join/2` or in a blocking call runs none of its tasks.
  - Probed: an actor on the main thread never answered `actor_call/3` while the main thread waited in `thread_join/2`.
- **A plain thread can `actor_call/3` an actor on another thread.** Probed: it got its reply. So HTTP handler threads can talk to the bridge actor.

**What the bridge needs:**
- **A blocking `SendMessage` waits.** It is A2A's default, and it waits until the task finishes or asks a question, which for a model with tools takes minutes. Served in the server's loop, it would hold up every other request: other clients, and the `GetTask` or `CancelTask` meant for the very task it waits on.
- **A stream stays open** for as long as its task runs.
- **A model call blocks its thread** until the model answers, and a tool may too.

**The design:**
- **The bridge actor** owns the task table and runs on a thread of its own (`thread(true)`), as `library(actors/webnodes)` keeps `'$node'` apart.
- **Each task actor** also gets a thread of its own, since a model call or a tool can block. `max_tasks(N)` caps them, for each caller (*Decisions*, 40).
- **Only the card's GET is answered in the server's loop.**
- **Every other request moves to a thread of its own with `http_spawn/2`, and its body is read there.** A body read in the loop held up every other request while it arrived, and a large one while it was parsed, the `GetTask` or `CancelTask` meant for that very task included.
  - `GetTask`, `ListTasks` and `CancelTask` are each an `actor_call/3` to the bridge, which answers from its table at once.
  - `SendMessage` without `returnImmediately` waits on its thread, and so do `SendStreamingMessage` and `SubscribeToTask`, which reply with `http_stream_reply/2` from it.
  - `workers(N)`, a pool of threads as SWI-Prolog's server has, was the other option (*Decisions*, 3). It would still help servers whose handlers don't spawn, and can come later on its own.

### How a waiting request hears from its task

A request on a thread of its own waits for its task to change: a blocking `SendMessage` until the task is terminal or interrupted, a stream for every event.
- Each task counts its changes. A blocking `SendMessage` asks the bridge `wait(TaskId, Seen)` with `actor_call/4`, Seen being the count its message left.
- The bridge answers at once with the task if it has changed since and is terminal or interrupted. If not, it holds the call's `From` and answers it with `actor_reply/2` when it is, or with `idle` after `keep_alive(Secs)`, 15 seconds unless given.
  - `actor_call/3` alone won't do: it gives up after 5 seconds, and a task runs for minutes.
  - The caller's own timeout, a minute longer, only guards against a bridge that has gone.
- A stream asks the same way, `events(TaskId, Seen)`, for the changes after the last it has seen, and is answered at the next.
  - The bridge keeps each task's latest changes for this, at least 100 of them and fewer than 200, and drops them a minute after the task ends.
  - A stream further behind than that gets the task's whole artifacts, each an `artifactUpdate` without `append`, which replaces the client's copy, and then the task's status. Status messages in between are missed; they are in the task's history.
  - A second `task` event would also do, but a client may expect only the one that starts the stream.
- On `idle`:
  - a blocking `SendMessage` asks again;
  - a stream writes an SSE comment, `: keep-alive`, then asks again.
- The comment keeps a proxy from closing a stream that is silent through a long model call: nginx closes one after 60 seconds by default. And a client that has hung up shows on that write, which ends the request quietly.
  - A stream's reply also says `X-Accel-Buffering: no`, so nginx passes each event on as it comes rather than buffering them.
- The bridge keeps no list of subscribers to clean up. Each call it holds is answered within 15 seconds, and an answer to a request that has ended is dropped.

### Streams

- `SendStreamingMessage` takes the same parameters as `SendMessage`, but for `returnImmediately`, which it ignores. Its first event is the task, as it stands once the message is taken, with `historyLength` applied.
- `SubscribeToTask` takes a task's `id`. Its first event is the task as it stands; a task already terminal gets `UnsupportedOperationError` instead, as the proto says.
- Then come the task's changes: a `statusUpdate` for each change of state or status message, and an `artifactUpdate` for each artifact emitted or appended to.
  - `append` and `lastChunk` are left out when false, as the SDK's server leaves out proto3's defaults.
  - `a2a_artifact/3`'s `last_chunk(true)` sets `lastChunk`.
- A stream ends after the update that makes its task terminal or `input_required`, as the SDK's server does. A client answers a question with a new `SendStreamingMessage`, which starts a new stream for the same task. A subscription to a task already waiting for input stays open till a change ends it, as the SDK's does; see decision 24.
- An error before the stream starts is a plain JSON-RPC response, as the SDK's server sends; a refusal at `max_tasks` is still a 503. An error once it has started, such as the task having been dropped by `keep/2` meanwhile, is an `error` event, and ends it.

### Threads it takes

- A task actor holds a thread from its first message until it ends, waits for a reply included.
- A request holds a request thread while it is read and answered, and a blocking `SendMessage`, a stream or a subscription for as long as it waits. So a blocking client costs two threads, and one with `returnImmediately` one, and a request thread for a moment.
- `max_tasks(N)` caps each caller's task actors. A `SendMessage` that would start one more is refused (*Decisions*, 11).
- `max_spawned(N)` caps each caller's request threads, one more getting 503. `a2a_serve/3` passes it to `http_server/2`, and checks the token first, so that each caller's requests are a pool of their own.
  - Requests with no valid token share one more pool. They are only refused, but reading a refused body can take 5 seconds.

### Cancelling

- `CancelTask` asks the bridge, which ends the task's actor with `actor_exit(Pid, kill)`.
  - Any other reason is an exit signal, which an actor that traps exits gets as a message and may ignore.
  - A thread actor ends through `thread_cancel/1`, and a blocking read gives way to that, so a task inside a model call or a tool stops too.
  - Probed: a killed thread actor ended at once, and its goal's `setup_call_cleanup/3` cleanup ran. One sharing a thread as a task got no cleanup, one more reason for a thread per task.
- The task turns `canceled` when the bridge sees the actor's `down` message. `CancelTask` waits for that, up to 2 seconds, then returns the task in whatever state it has.
- A task already in a terminal state gets `TaskNotCancelableError`.

### Tasks waiting for a reply

- A task in `input_required` holds its thread until the client answers, which may be never. Abandoned conversations would fill their caller's `max_tasks` for good.
- So `a2a_ask/2` waits at most `ask_timeout(Secs)`, an hour unless given. Then the task ends `failed`, with a status message saying no reply came.
- `keep(N, Secs)` doesn't cover this: it drops finished tasks and idle contexts, not tasks still running.

### Terms

How A2A's objects look to Prolog, on both sides of the bridge.

- **JSON values** are `json_chars//1` terms of `library(json)`, as `library(llm)` and `library(mcp)` use them.
- **A part** is one of these:
  - `text(String)`;
  - `data(JSON)`;
  - `url(URL, Opts)`, a file by reference;
  - `raw(Bytes, Opts)`, Bytes a string holding the bytes, sent as base64. A list of byte values would cost a list cell per byte.

  Opts may hold `media_type(T)`, `filename(F)` and `metadata(JSON)`. `text/2` and `data/2` take the same options as their second argument.
- **A string where parts are expected** means `[text(String)]`.
- **States** are the atoms `submitted`, `working`, `input_required`, `auth_required`, `completed`, `failed`, `canceled` and `rejected`. They are `TASK_STATE_*` on the wire.
- **Roles** are `user` and `agent`.
- **On the calling side**, a reply is one of these:
  - `task(Id, ContextId, State, Info)`. Info is a list that may hold `message(Parts)` (the status message), `artifacts(As)` and `history(Ms)`.
    - Each artifact is `artifact(Id, Name, Parts)`.
    - Each history entry is `message(Role, Parts)`.
  - `message(Parts, Info)`, for an agent that answers without a task. Info may hold `context(Id)` and `task(Id)`.
  - An artifact's name is `none` when the agent gives none.
- **A stream's events** are replies, and these:
  - `status(TaskId, ContextId, State, Info)`, Info holding `message(Parts)` if the status has one;
  - `artifact(TaskId, ContextId, Artifact, Info)`, Info holding `append(true)`, when the parts add to those of the artifact with the same id, and `last_chunk(true)`.

### Serving: what the agent writes

There are three forms, all served by one predicate.

**1. Model plus tools, no code.** The agent is `llm_agent/4` with a tool list, the same list `mcp_serve/3` takes.
- Each message's text parts become a user message.
- The reply becomes the task's final message.
- The model's tool calls run as in `llm_agent/4`.
- Each tool can also appear as a skill on the card.

**2. A goal per task.** `call(Goal, Parts)` runs in the task's actor, Parts being the first message's. The goal uses a small set of calls into the bridge:
- `a2a_status(Parts)`: stays `working`, with a status message;
- `a2a_artifact(Name, Parts)`: emits an artifact;
- `a2a_artifact(Name, Parts, Opts)`, with `append(true)`, adding Parts to the artifact last sent as Name, `last_chunk(true)`, marking the stream's update as the artifact's last, and `description(Text)`; any other option is an error;
- `a2a_ask(Parts, Reply)`: moves the task to `input_required`, waits for the client's next message, and gives its parts as Reply;
- `a2a_task(Id, ContextId)`: the task's ids;
- `a2a_reply(Parts)`: the final message;
- `a2a_reject(Parts)`: refuses the task, which ends `rejected`.

**3. A process group.** Each task goes to one member of a group, as `a2a_forward(Group, Parts)` sends it; a goal can call that too. See *Gateways from groups*.

How the task ends:
- The goal succeeds: `completed`, with the message from `a2a_reply/1`, if it called it.
- It fails or raises: `failed`, with a message saying which. What it raised is printed on the server's `user_error` with the task's id, and not sent, as it can name files and hosts of the server. A goal with something to tell the caller uses `a2a_reject/1`.

The entry point mirrors `mcp_serve/3`:

	a2a_serve(http(Port), Agent, Options)

- **Agent** is `tools(Model, Tools)` for the first form, `goal(Goal)` for the second, or `group(Group)` for the third.
- **Options** include:
  - `card(Card)`;
  - `path(Path)`, the JSON-RPC endpoint and the base of the HTTP+JSON paths (`/a2a` by default);
  - `bindings(Bs)`, the bindings served and listed in the card, in that order (*HTTP+JSON*);
  - `url(URL)`, the endpoint the card names, if not the request's own scheme, host and port;
  - `token(Token)`: as in `mcp_serve/3`, bind every address and require `Authorization: Bearer Token`. Without it, bind 127.0.0.1 only;
  - `tokens([Token-Caller, ...])`, a caller per token (*Trust*);
  - `origins(Origins)`, as in `mcp_serve/3`;
  - `ssl(SSL)`, `timeout(Secs)` and `started(Goal)`;
  - `max_tasks(N)`, and `max_spawned(N)` for `http_server/2` (*Threads it takes*);
  - `max_body(Bytes)` (*Trust*);
  - `ask_timeout(Secs)` (*Tasks waiting for a reply*);
  - `member_timeout(Secs)`, how long a call to a group's member waits, 300 unless given (*Gateways from groups*);
  - `keep(N, Secs)` for finished tasks and contexts, at most N of each for a caller;
  - `turns(N)`, the turns of a context kept as history (*Conversations*), and at most a million characters of them;
  - `keep_alive(Secs)`, how long a stream may be quiet before it gets a comment, 15 unless given (*How a waiting request hears from its task*).

  Any other option raises `domain_error(a2a_option, Option)`, as a misspelt `token(Token)` would leave the server open.

### Conversations

**The goal form** handles several turns with `a2a_ask/2`: the task stays open in `input_required` between turns. A context is only an id it can read with `a2a_task/2`, and `a2a_message_id/1` gives the id of the message it last took, the first or an answer's; see decision 25.

**The model-plus-tools form** needs a choice about what a follow-up message does:
- **Option: a task per turn.**
  - Each message gets a reply, and its task completes.
  - A later message in the same `contextId`, without a `taskId`, starts a new task. That task's model call carries the context's history, which the bridge keeps.
  - This fits A2A's rule that a finished task takes no more messages.
- **Option: a task per conversation.** It is left in `input_required` after each reply, and every later message continues it. Then no conversation ever ends, and the table can only drop one by age.
- **Suggested:** a task per turn.
  - The history kept is the user and agent turns, not the tool calls.
  - It is capped at `turns(N)` turns, 20 unless given, and at a million characters, kept per caller, and dropped with the context by `keep/2`.
  - `keep(N, _)` keeps at most N of a caller's contexts, as it does finished tasks, those least recently used dropped first.

**A tool that needs a person.** An option `ask(true)` could give the model a built-in tool, `ask_user`. Calling it would move the task to `input_required`, and the next message's text would become the tool's result. That can come later.

**Task or message.** A2A lets an agent answer with a bare message and no task.
- **Option: always a task.** Then `GetTask` works for every reply, and artifacts have a home.
- **Option: a message for the model-plus-tools form,** which is lighter.
- **Suggested:** always a task. Clients must handle both anyway.

### The card

The card is a Prolog term, made JSON when served:

	card(Name, Description, Version, Skills, Options)

- Each skill is `skill(Id, Name, Description, Tags, Examples)`.
- `supportedInterfaces` has an entry for each binding the server speaks, `JSONRPC` and `HTTP+JSON`, both at the server's own URL with `protocolVersion` `1.0`.
- `capabilities` says `streaming`, `pushNotifications` only when `push(Options)` is given, and `extendedAgentCard` only when `extended_card(Card)` is.
- `securitySchemes` comes from `token(_)`, as an HTTP bearer scheme.
- **The extended card.** `extended_card(Card)` gives the card `GetExtendedAgentCard` answers with: a `card(...)` term, checked as the server starts, or a goal, `call(Goal, Caller, Card)`, giving each caller its own, as the spec allows and the SDK's `extended_card_modifier` does.
  - Its interfaces, capabilities and `securitySchemes` are the server's, as for the public card; only the name, description, version, skills and options are its own.
  - It needs `token(T)` or `tokens(Ts)`, as the spec says the operation must ask for authentication; see decision 19.
  - Over HTTP+JSON it comes with `Cache-Control: private, max-age=300` and `Vary: Authorization`, as section 13.3 asks for caching headers and a goal's card is the caller's; there is no ETag, as a goal may give each call another card.
  - Errors, as section 3.3.4 has them and the SDK's server gives them: without the option, `UnsupportedOperationError`, first built as `ExtendedAgentCardNotConfiguredError`; a goal that fails for the caller, `ExtendedAgentCardNotConfiguredError`; one that raises, A2A's own errors too, or gives a term that isn't a card, an internal error, printed.
  - The calling side's `a2a_extended_card/3` asks only when the card says `extendedAgentCard`, as the SDK's client does, and otherwise gives the card itself. See decision 20 for what it does with the card.
- **Signed cards.** `sign(Key, [kid(Kid)])` signs the card and the extended card with Key, a P-256, P-384 or P-521 key as `load_private_key/3` reads it, as ES256, ES384 or ES512, or an RSA key of 2048 bits or more, as RS256. `jku(URL)` goes in the header too. Given more than once, each key signs, so a key can be rotated.
  - It needs `url(URL)`: without it the card's interfaces come from each request's `Host`, and a server that signed them would sign whatever URL a client named. See decision 21.
  - The payload is the card as section 8.4 has it: without `signatures`, without fields A2A's protobuf schema doesn't have, and without those at their defaults unless the schema marks them required or present when set, made canonical by `json_canonical//1`.
  - The Python SDK makes it canonical otherwise: through protobuf, which drops a required field at its default too, then without every empty string, list and object. Its main branch writes that as JCS; a2a-sdk 1.1.0 writes it with Python's `json.dumps`, which sorts members by code point rather than UTF-16 unit, writes a struct's numbers as floats, `1.0` where JCS writes `1`, and escapes non-ASCII characters as `\uXXXX`. Where a form differs, the card carries a signature over it too, so a card can carry three for each key: one more when the SDK's form leaves out an empty value, such as no skills or the empty scope list in the bearer requirement every card served with a token has, and one more when 1.1.0's text differs again, as non-ASCII text makes it. See decision 22.
  - The header is `{"alg", "kid", "typ": "JOSE"}`, with `jku` if given, as JCS. An RSA signature is the same each time but ECDSA's are random, so the public card is signed once, as the server starts, and keeps its ETag; a goal's extended card is signed on each request.
  - The calling side's `keys([Kid-Key, ...])`, on `a2a_card/3` and every predicate that reads a card, takes only a card that a listed key signed: a signature whose `kid` is listed, whose `alg` is the one that key's curve has, or for an RSA key RS256, RS384 or RS512, that the key verifies over one of the forms. Anything else raises `permission_error(trust, a2a_card, URL)`. The card is then read from the form that signature is over: the spec's leaves out what A2A's schema hasn't, such as the 0.3 keys the SDK's server adds to a security scheme, and the SDK's leaves out every empty value too, so an empty field added beside a signature over the SDK's form isn't read. See decision 23.
  - A card fetched without `keys(Keys)` isn't read for signatures at all. With them, the first 32 signatures are read, and a signature is hashed only when a listed key has its `kid` and `alg`.
- **From tools.** With the `tools(...)` form and no `card(Card)`, each tool gives a skill: its name as `id` and `name`, its description, and no tags. A `card(Card)` names them instead.
  - The tool's JSON Schema has no field to go in. Options: put it in the skill's description, or accept `data` parts that fit it and say so in the description.
  - Built so far: neither. A `data` part reaches the model as JSON text, and the model decides what to do with it.
- **From groups.** `docs/web-actors.md` (gap 2) has each group member carry a Card term, and says the bridge would publish it as an Agent Card. Two ways to do that:
  - Option: one gateway is one agent, its skills drawn from the members of chosen groups. A task is routed to a member by skill, through `actor_call/3`.
  - Option: one agent card per member, using A2A's `tenant` or a path per agent under one host.
  - The first fits how A2A clients find agents, one card per domain. Built so far: a pool, whose card is fixed; see *Gateways from groups* and decision 28.

### HTTP+JSON

`a2a_serve/3` speaks both bindings at the same path unless `bindings(Bs)` names them: a non-empty list of `jsonrpc` and `http_json`, in the card's order.

- **Paths** are those of the Operations table, under the server's path, matched a segment at a time once decoded, so a server path holding a space or `é` is found as clients encode it. Each `GET` path but a subscription's takes `HEAD` too, as a `HEAD` there would start a stream. Tenants aren't served, so the card names none and a path with one gets 404.
- **The same handlers.** Each path gives a JSON-RPC method and its params, read from the path, the query or the body as the SDK's server reads them:
  - a query field's last value is taken, a field the method doesn't take is ignored, and a status may be its enum's number;
  - an empty value is no value, as proto3 takes an empty string, where the SDK refuses an empty number or time;
  - `CancelTask`'s body is ignored, as it holds only fields from the path;
  - `SubscribeToTask` takes `GET`, as the proto has it, and `POST`, as the SDK's client sends it.
- **Replies.** A result is sent as JSON-RPC's result is, bare, with 200.
  - An error is `google.rpc.Status` as JSON, as the SDK sends it: `{"error": {"code", "status", "message", "details": [ErrorInfo]}}`, with the HTTP status as its `code`.
  - Each A2A error has the SDK's HTTP status, gRPC status and `ErrorInfo` reason: an unknown task and an unknown method 404, an internal error or a bad reply from the agent 500, the rest 400. A body that isn't JSON is 400 with the reason `INVALID_REQUEST`, as the SDK has it.
  - A path not known gets 404, and a method a path doesn't take 405 with `Allow`.
  - Without `push(Options)` the push-notification paths answer `PushNotificationNotSupportedError`, and without `extended_card(Card)` `/extendedAgentCard` answers `UnsupportedOperationError`.
- **Streams.** Each `data:` line holds a bare `StreamResponse`. An error during the stream is `event: error` holding the error as above; one before it is a plain JSON error with its HTTP status.

### Push notifications

`push(Options)` turns them on. Without it the four config methods answer `PushNotificationNotSupportedError`, and a config inside a message is ignored, as the SDK's server does when it has no config store.

- **Configs.** `CreateTaskPushNotificationConfig`, and `configuration.taskPushNotificationConfig` in `SendMessage`, take a URL, a token and an `authentication` of a scheme and credentials.
  - The id is the client's, else the task's, as in the SDK. A config with an id the task has already replaces it, again as in the SDK.
  - A task has at most `configs(N)`, 10 unless given. One more is -32602, and a message whose config would be one more is refused before the task hears it.
  - An id is at most 256 characters, a URL 2048, a scheme 64, and a token or credentials 4096, so a config can't hold the server's memory or send a header a webhook would refuse.
  - A config made on a task that has ended is kept, and sent nothing.
  - Configs are kept in the task's entry, so they go when it goes. `Get` of an unknown id is `TaskNotFoundError`, as the spec says; `Delete` of one succeeds, as the spec's idempotence asks; `List` gives them all, oldest first, with no `nextPageToken`.
  - `Get` and `List` give the token and credentials back, as the SDK does. The spec asks that they be kept as secrets, but not that they be hidden from the client who set them.
  - Delete answers `{}` over both bindings, the proto's `Empty`. The SDK answers `null` over JSON-RPC.
- **What a webhook gets.** Each task with configs has a sender, an actor on a thread of its own, that POSTs to each config in turn what a subscription gets: the task as it was when the config came, then each change after, in order.
  - Unlike a stream, it doesn't stop at `input_required`: a client that registered a webhook wants to hear the rest without asking again.
  - It stops once the task has ended and each config has had every change, or when the task has no configs left. Stopping the server kills it.
  - The sender asks the bridge for the task's configs before each POST and each retry, so it always works from them as they are. The bridge keeps for it only the task as it was when each config it hasn't yet seen came: at most `configs(N)` copies, however many requests a client sends.
  - A config replaced, by `Create` with its id or by a message carrying it, changes in place: the next POST, a retry included, goes to its new URL, with its new token, and nothing already sent is sent again. A POST already on its way finishes.
  - A config deleted is sent nothing more, not even a retry, but for a POST already on its way. One deleted and made again with the same id is a new config, and gets the task afresh.
  - Each POST is a bare `StreamResponse`, as `application/a2a+json`, the spec's content type; the SDK sends `application/json`.
  - The token goes as `X-A2A-Notification-Token`, as the SDK sends it, since the spec names no header. The `authentication` goes as `Authorization: Scheme Credentials`, as the spec says it MUST; the SDK sends it from 1.2.0.
- **Failures.** A POST that gets 2xx is delivered.
  - 408, 429, 5xx, no connection, or no reply within `timeout(Secs)` (10 unless given) is tried again, `retries(N)` times (3 unless given), a second later and twice as long each time after, but only while the webhook's last POST succeeded.
  - A redirect, any other status, a reply whose status isn't an integer, or retries run out fails that change, and the webhook is sent the next.
  - An address refused fails it at once if the URL's host now has no address allowed; otherwise it is tried again, as no connection is.
  - After 3 failures in a row, a webhook is sent only the task's last change, so that its client still learns how the task ended. A webhook replaced starts afresh.
  - The SDK doesn't retry, and sends every change whatever became of the last.
  - Each POST runs on a thread of its own, linked to its sender, which kills it after `timeout(Secs)`: connecting and a TLS handshake heed no time limit in `http_open/3`.
- **Which addresses.** A webhook gets requests only at an address whose `ip_class/2` is in `addresses(Classes)`, `[global]` unless given. Tests pass `[loopback]`.
  - The URL must be `http` or `https`, with no space, control character, userinfo or fragment, and its host must have an address allowed, when the config is made; that gives the client an error at once.
  - A host with no address at all gets the same answer as one whose addresses are all refused, so a client can't learn which names the server's network resolves.
  - Each POST checks again, through `http_open/3`'s `address_filter(Filter)`, at the address it connects to. So a name that resolves first to a public address and then to a private one, as in DNS rebinding, still gets nothing.
  - A POST follows no redirect, and the token and credentials can't hold a control character, so they can't add a header.
- **Threads.** A sender holds a thread, and one more while a POST is on its way.
  - There are at most `max_tasks(N)` senders for each caller's tasks, 100 unless given, so at most 200 threads a caller with the defaults. A message with a config, or a config, that would start one more gets 503, as a message that would start one more task does.
  - A webhook that is slow to answer holds up its task's others. One that answers just within `timeout(Secs)` holds them up by that much on every change.
  - One that fails holds them up longest on the first change it fails after a success, which it is tried for again: `(1 + retries(N))` times `timeout(Secs)` and the waits between, 4 × 10 + 1 + 2 + 4 = 47 s with the defaults. On each of its next two failures, by up to `timeout(Secs)`; after that it is sent only the task's last change.
  - A finished task whose sender still runs is kept, and not counted against `keep(N, Secs)`. Once its sender ends it is counted again, and dropped first if there are too many, as the oldest.

### Calling: remote agents as actors and tools

- **The card.** `a2a_card(URL, Card)` fetches a remote card, and gives it as `card(...)` takes it, with the interfaces and capabilities added to its options.
  - It reads liberally, as the Python SDK does: a field left out or null is taken as empty, and only one of the wrong type is refused. A card with no `supportedInterfaces`, as 0.3's are, has its `url`, `preferredTransport` and `additionalInterfaces` taken as its interfaces.
  - It is kept for its `Cache-Control` max-age less its `Age`, then asked for again with `If-None-Match`. A 304 keeps it, with its old max-age if the 304 gives none. At most 100 cards are kept.
  - Its redirects are followed one at a time, ten at most. One to `http` of a card asked for over `https`, at any hop, is refused with `permission_error(redirect, a2a_card, URL)`, URL the one redirected to, as anyone on that hop could pick the card, and the card decides where a token goes. More than ten are refused the same way, as is one to a URL with a space or control character in it. Credentials in the card's URL go on only to the same origin, as `http_open/3`'s do.
  - The client uses the first interface in the card's order that it speaks: `JSONRPC` or `HTTP+JSON`, its version 1.0, with or without a patch number, and its URL `http://` or `https://` with no space or control character in it, as those would let the card write the request line and headers. An `HTTP+JSON` URL with a query or fragment is passed over, as paths go after it. `a2a_card/2` gives a card without one; a call to its agent raises `a2a_error(-32009, _)`.
  - It sends the interface's `tenant` with each request: among the params over JSON-RPC, and as the first path segment over HTTP+JSON.
  - Over HTTP+JSON, ids and the tenant go in the path with every byte but letters, digits, `-`, `_` and `~` percent-encoded, so that an id holding `/`, `:` or `.` stays one segment. The SDK's client sends them as they are. A server that decodes the path before routing it, as the SDK's does through Starlette, still can't route an id holding `/`, and answers its own 404.
- `a2a_send(URL, Parts, Reply, Options)` makes one blocking `SendMessage`. Reply is as in *Terms*. A task without a `contextId`, which the Python SDK allows, gets `[]`.
  - Options: `context(Id)`, `task(Id)`, `token(T)`, `timeout(Secs)`, `history_length(N)`, `return_immediately(Bool)` and `accepted_output_modes(Types)`.
  - A token is sent to the endpoint of a card fetched over `https` only if that endpoint is `https` too; otherwise the call raises `permission_error(send, a2a_token, URL)`, as a card would otherwise send its caller's token in clear wherever it liked.
- `a2a_get/3,4` and `a2a_cancel/3,4` map onto `GetTask` and `CancelTask`.
- **Errors.** A JSON-RPC error raises `a2a_error(Code, Message)`: with HTTP status 200, or with another if the body is JSON-RPC 2.0's with an integer code. Any other HTTP status raises `a2a_error(http(Code), Text)`, as a gateway's own error body would otherwise pass for the agent's. A reply A2A doesn't allow raises `a2a_error(-32006, Text)`, as the Python SDK's `InvalidAgentResponseError`. Each comes as `error(E, Predicate)`.
  - Over HTTP+JSON, an error whose first `ErrorInfo` has a reason A2A names raises `a2a_error(Code, Message)` with that reason's JSON-RPC code, as the SDK's client maps it; any other raises `a2a_error(http(Code), Text)`, Text the error's `message` if it has one. An `error` event in a stream is read the same way, its `code` as the HTTP status; one with no `code` raises `a2a_error(-32006, _)` with its message.
- **As an actor:** `a2a_actor(URL, Pid)` spawns a proxy, a `gen_server` on a thread of its own, and `actor_call(Pid, Parts, Reply, Timeout)` runs a task. `actor_call/3`'s 5 seconds are too short for most agents.
  - Each call is a `SendMessage` on a thread of its own, so a slow agent holds up no other caller.
  - A call with parts starts a new task in its caller's context, kept for the caller's next calls.
  - A task in `input_required` comes back as `ask(TaskId, Parts)`. A call `answer(TaskId, Parts)` continues it, from any caller, so a task asked by one actor can be answered by another. One in `auth_required` is answered the same way, but isn't held as asking, as the authorization may come out of band and the task go on. A second answer while the first is on its way is refused with `permission_error(answer, a2a_task, TaskId)`.
  - A caller that calls again while its last call runs has given up on it: that call's reply is dropped, and the tasks it leaves open, the one it answered and one a message names among them, are cancelled, even if the call it makes now raises.
  - At most `keep(N)` callers' contexts are kept, 100 unless given, the least recently used idle ones dropped. At most `keep(N)` tasks asking for input are kept too, the oldest cancelled. A task being answered isn't counted. An answer that raises puts it back, unless the agent says the task is unknown, with -32001, or refuses the answer with another JSON-RPC error and a `GetTask` then finds the task ended or unknown. Agents refuse an answer to an ended task with -32004, or -32602 as a2a-sdk 1.1.0 does, and -32004 also refuses one to a task not waiting for input. That `GetTask` waits no longer than one read of the call, nor 10 seconds. One answered by a message, which leaves a task as it was, goes back too. Each cancel is sent from a thread of its own, after the reply, so the proxy waits for none.
  - Each worker hands its outcome to the proxy and waits for it to be taken, which the proxy does as it replies, with no kill between the two. A worker whose call was given up on, or whose proxy has gone, stopped or killed, cancels the task its call leaves open. Stopping the actor also cancels the tasks still asking; killing it skips that, as it skips `terminate`.
  - The proxy traps exits, as a `gen_server` under a supervisor does, so that each way it ends runs `terminate`. Linked to its starter, by `link(true)`, it stops when the starter ends, however it ends, as OTP's `start_link` does. An exit signal from any other actor, through a link or `actor_exit/2`, stops it unless its reason is `true`.
  - The card is read once, as the actor starts, and the tool's as it is made: a card that changes later isn't seen.
  - `a2a_actor/3` takes `name/1`, `link/1` and `monitor/1` as `actor_spawn/3` does, and the options of `a2a_send/4` but those of one message: `context/1`, `task/1` and `return_immediately/1`.
  - Remote A2A agents then join a Web Actors system like any other actor: monitored, linked, and found through groups.
- **As a tool:** `a2a_tool(URL, Tool)` builds a `tool(Name, Description, Schema, Goal)` from the remote card, with the schema `{"message": string}`.
  - The name is the card's, each character models don't take (all but letters, digits, `_` and `-`) made `_`, and at most 64 of them, unless `a2a_tool/3` has `name(Atom)`. The description lists the skills.
  - Each call is a task of its own, and its result the reply's text. A task not ended, or named by a message, is cancelled. One that asks gives its question as the result. One that ends otherwise than completed, or doesn't end, raises `a2a_error(State, Text)`, Text an atom, which the tool loop gives the model as an error. The agent's own errors give their message as an atom too.
  - `llm_agent/4` can then delegate to it.
  - `mcp_serve/3` can offer it to an MCP host.
- **Streams.** Since v4.1.10 `http_open/3` reads a chunked body as it arrives, so the calling side can follow other servers' streams: `a2a_stream(URL, Parts, Goal, Options)` calls Goal on each event as it comes.
  - It stops after an event that ends the task or asks for input, as the server's streams do. One that waits for authorization doesn't stop it, as the authorization may come out of band and the task go on; a stream that ends there ends `a2a_stream/4` too. A stream that ends before any of these raises `a2a_error(-32006, _)`, and an `error` event raises its error.
  - Lines are read a character at a time, so an event ended by CR alone is given as it comes. That costs about a fifth more than reading by lines: 20,000 events take 2.7 seconds, against 2.2. Each line is written to a string as it is read, so a 2 MB event takes 14 MB at its peak, where a list of its characters took 235 MB.
  - Goal failing or raising closes the stream, and `a2a_stream/4` fails or raises. The task goes on at the agent.
  - An agent whose card says it doesn't stream gets a `SendMessage`, and Goal its reply.
  - A chunk with bad framing makes the next read raise `io_error(read, S)`, which `a2a_stream/4` passes on.

### Gateways from groups

One A2A endpoint in front of the actors of chosen process groups (gap 2 of `docs/web-actors.md`). It is one agent per gateway (decision 7): one card, and the gateway decides which member takes a task, as `SendMessage` names no skill.

**Three ways in** (decision 27):
- **A pool:** `group(Group)` as the agent. Every task goes to one member of Group, with no model. Built.
- **A goal:** `goal(G)` picks a group from the parts and calls `a2a_forward(Group, Parts)`. Built.
- **A model:** `group(Group)` entries in `tools(Model, Tools)`, each distinct member card a tool the model may call, and the card's skills read from the same cards (decisions 28 to 30 and 35). Built: *Member tools*, below.
- Not built: a client naming a skill in a message's metadata, and a card per member.

**The call.** `a2a_forward(+Group, +Parts)`, only inside a task, asks one member and completes the task with its reply, as `a2a_reply/1` does, or rejects it, as `a2a_reject/1` does. `a2a_forward(+Group, +Parts, -Answer, +Options)` asks anywhere, a task, a tool's goal or any actor, Answer being `reply(Parts)` or `reject(Parts)`.
- Options: `timeout(Secs)`, `member_timeout(Secs)` in a task and 300 elsewhere unless given, or `infinite`. `a2a_serve/3`'s `member_timeout(Secs)` is 300 unless given.
- Group is a ground term, checked as `pg_join/3` checks it.

**Which member** (decisions 31 to 33):
- A member qualifies when `pg_members/2` lists it on this node or a trusted peer. A restricted peer's members are left out, as their replies to a task's Pid are dropped, and so would only time out.
- A call starts at a random member and goes on to the next only past one the call never reached (`existence_error`, which a peer that restricts this node gives too, or the member's node refusing the message as larger than its `max_message_size`), or one that answered `error(busy)`. A member that took the call may have acted, so it isn't called again.
- With none left, the call raises at once, and a task fails: "No member could take the task" (decision 37).
- Where `library(actors/webnodes)` isn't loaded, no node can have started, so a group has no members; `library(a2a)` doesn't load it (decision 39).

**A member** (decision 34):
- It gets `actor_call(Pid, a2a(Group, Parts, Info), Answer, Secs)`. Parts are as a goal gets them. Info holds `task(Id)`, `context(Ctx)` and `caller(Caller)` in a task, and is `[]` elsewhere. A context id is the client's, so a member keeps a conversation's state under Caller and Ctx together.
- It answers `reply(Parts)`, `reject(Parts)` or `error(E)`, `error(busy)` passing the call on.
- It can't yet ask, or send status or artifacts. Options: `ask(Parts, Cont)`, and events sent to the task's Pid.

**Errors** (decision 36) are `error(a2a_member(Group, Why), _)`, Why being `none`, `busy`, `too_big`, `timeout`, `ended`, `bad_answer` or `error(E)`. A task failing with one says why in plain text, naming no Pid, node or group: "No member could take the task", "Every member is busy", "The task is too large for any member", "No member answered in time", "The member ended before it answered", "The member's answer could not be read", or "The member failed", E being printed on the server with the task's id.

**The card.** The pool's default card is the goal form's, one skill `agent`, so no group name is published. It is built and signed once, as for the other forms, and keeps its ETag as members come and go. A card whose skills name a group is live; see *Member tools*.

**Lifecycle:**
- A join is seen by the next task once `'$pg'` has it; seeds take up to 5 s.
- A leave stops new work, and a call in flight finishes, as in Erlang's `pg`.
- A member that dies mid-call, or whose node goes, ends the call as `ended`, and it isn't retried.
- `CancelTask` kills the task actor, as now; the member's late reply is dropped. The member learns of the cancel only by monitoring the Pid in From (decision 38), and serves other tasks on.
- A member on the gateway's node needs a thread of its own, as a task actor on the thread that runs `http_server/2` never runs (*Threads and requests*). `node_start/1` must come before the gateway, as before any actor.

**Member tools** (step 2; decisions 28 to 30 and 35):
- **A member card** is `pg_join/3`'s Card as `[name(N), description(D)]`, with `schema(S)`, `tags(Ts)` and `examples(Es)` optional and anything else left for other readers.
  - The schema is JSON text or a `json_chars//1` term for an object, `{"message": string}` unless given, as `a2a_tool/2` uses.
  - Any other card, `[]` among them, a card with no name or description, or one whose schema doesn't parse or isn't for an object, gives no tool and no skill. Its member stays in the group for pools and `a2a_forward`.
  - No cap is put on the cards or their text: members on trusted nodes are trusted with the card and the model's prompt.
- **The tools.** At each task's start, on its own thread, each `group(Group)` entry is replaced by a tool for each distinct card of a member on this node or a trusted peer, after the other tools. The list stays fixed for the task.
  - The name is the card's name as `a2a_tool/2` makes one: letters, digits, `_` and `-`, at most 64. Equal cards are replicas of one tool. Other cards with one name, or with another tool's, get `_2`, `_3` in standard order, the base cut to keep 64 characters.
  - With group entries and no tool at all, the task fails at once with "No member could take the task", and the model is not asked.
- **A call** reads the groups' members again, keeps those whose card is the tool's, and calls one as `a2a_forward` does: a random start, the next only past one never reached or busy.
  - The member gets `actor_call(Pid, Args, Result, Secs)`, Args the model's arguments, checked against the schema, as `mcp_serve/3`'s tool whose goal is `actor_call(Pid)` sends them. One member can serve both.
  - It answers the result, text, JSON or a number; `error(busy)` passes the call on, and `error(E)` reaches the model as `Error: a2a_member(Tool,error(E))`.
  - Other failures reach the model as `a2a_member(Tool, Why)`, Why as for a pool, naming no Pid or node: `none` once every replica has left, `timeout` past `member_timeout(Secs)`, `ended` when it dies.
  - Context and caller aren't sent, and members can't yet ask, or send status or artifacts.
- **The live card.** A card whose skills hold `group(Group)` beside `skill/5` is live, as the tools form's default card is when Tools has group entries: its own skills, then `group(G)` for each group entry.
  - At each GET, in the server's loop, its skills are followed by one for each distinct member card of those groups, as `skill(Tool, Name, Description, Tags, Examples)`, named as the tools are, with the card's own skill ids taken.
  - The last card served is kept for the server: when the groups' members are the same it is served again, and when the skills are the same it isn't built or signed again. So its ETag, and its signatures, change only when a distinct card joins or the last of one leaves.
  - Max-age stays 300, and the version stays as given.
  - The extended card refuses `group(G)` as a skill, with `type_error(a2a_skill, group(G))`, as it serves no groups.

### Trust

- **A gateway is a trust boundary,** as `library(mcp)` is. Its clients get whatever its agent does, on trusted nodes.
- **What it binds.** It listens on loopback unless given a token. It wants HTTPS (`ssl(...)`) whenever it listens beyond loopback.
- **Task ids** are random and scoped to the caller. One token is one caller. Several tokens, `tokens([Token-Caller, ...])`, keep each caller's tasks and contexts apart, as the spec asks, and `max_tasks(N)`, `max_spawned(N)` and `keep(N, Secs)` count each caller's alone.
- **Origin.** Requests with an `Origin` header are refused unless listed, against DNS rebinding, as in `library(mcp)`.
- **Host.** A browser sends no `Origin` with a same-origin `GET`, so a page on a name rebound to loopback could read HTTP+JSON's `GET`s. A server with no token answers a `GET` or `HEAD` only when its `Host` is `localhost`, `127.0.0.1`, `[::1]` or the host of `url(URL)`, and gives the rest 403. A `POST` carries `Origin`, and the card is public.
- **Request size.** File parts come base64 inside the JSON body, and `http_read_data/3` reads a body whole.
  - So the token is checked first, as `library(mcp)` does. Then a body whose `Content-Length` is over `max_body(Bytes)`, 1 MB unless given, gets 413, and a JSON-RPC call, `message:send` or `message:stream` without a `Content-Length`, or any chunked request, gets 411.
  - Parsing a 1 MB message and writing it back as JSON takes about a second, on the request's own thread.
  - Up to 1 MB of a refused body is read and dropped first, as `http_server/2` does before a 503, so a client still sending gets the 401, 404 or 413. One sending more may still see a reset.
- **Memory.** Text kept in tasks and contexts, ids included, is held as packed strings, a byte or so a character, where a list of characters takes a hundred bytes or more a character. With the defaults, finished tasks keep at most about 100 MB of what each caller sent, and contexts as much again.
  - An artifact's parts are kept newest first, so appending a chunk costs only the chunk. Appending to the end of a list copied the whole artifact each time, and 20,000 chunks took 40 seconds.
  - `library(mcp)` has no such cap yet.
- **Push notifications** let a client make the server POST to a URL of its choosing. So the server checks each address it connects to, and sends only to public ones unless told otherwise. The threads they take are bounded by `max_tasks(N)` (*Push notifications*).
- **Other schemes.** OAuth2 and OpenID Connect are left to a reverse proxy in front, which the card can still declare.
- **Groups.** Any actor on a trusted node that joins a gateway's group gets its clients' tasks, so a group's name is a capability among trusted nodes. Members on restricted peers are never called.

## What Trealla has, and what it lacks

**Has:**
- `http_server/2`, and the JSON-RPC handling and `Origin` and token checks of `library(mcp)`;
- since v4.1.10, `http_spawn/2` and `max_spawned(N)`, `http_stream_reply/2`, and chunked bodies read by `http_open/3` as they arrive;
- `library(json)`, and the schema checks and tool runner of `library(llm)`;
- actors on tasks or threads, monitors, process groups and nodes, and `actor_reply/2` for a call answered later;
- `uuid/1`, `crypto_n_random_bytes/2`, `sha_hash/3`, `hmac_sha/4`, `base64/3` and `get_time/1`.

**Lacked, now built on main:**
1. **Public-key signatures for signed cards.** Trealla had hashes and HMACs but no ES256 or RSA signing. Options:
   - a C builtin over the TLS library's signing calls, in TLS builds only, named as SWI-Prolog's `library(crypto)` names them (`ecdsa_sign/4`);
   - the FFI to libcrypto;
   - sign the card outside tpl and serve it as given.

   Built: the first, as `ecdsa_sign/4`, `ecdsa_verify/4`, `load_private_key/3` and `load_public_key/2`, on EC keys over P-256, P-384 and P-521, with each TLS library tpl builds with: OpenSSL 3 and 4, LibreSSL, wolfSSL and mbed TLS 3 and 4. SWI-Prolog verifies its signatures, and it verifies SWI-Prolog's and the `openssl` command's. RSA came later, as `rsa_sign/4` and `rsa_verify/4`; A2A's example is ES256.
2. **Canonical JSON (JCS)** for signing: sorted keys and ECMAScript number formatting. Built as `json_canonical//1` in `library(json)`, with `write/1` now giving the shortest digits for powers of two, where it gave 17, which JCS's numbers need, and `json_chars//1` reading a float as the double nearest its text, where it was often a unit off in the last place, so a card read and made canonical again keeps its numbers.

**Lacks:**
1. **gRPC:** HTTP/2 and protobuf. Not planned; the two HTTP bindings cover the clients that matter.

## Testing

**In the tree**, in `make misc`, as `tests/misc/mcp_http.sh` does for MCP. Steps 1 and 2's are in `tests/misc/a2a_http.sh`:
- A shell test starts a tpl server, and a tpl client posts JSON-RPC to it through `http_open/3`.
- The model-plus-tools form uses a stub model server, as `llm_tools.pl` does.
- Cases:
  - each method, and each error code the bridge raises;
  - a missing or unsupported `A2A-Version`;
  - multi-turn through `a2a_ask/2`, and through a context's history;
  - `CancelTask` during a stalled model call, with a stub model that never answers;
  - a stream silent for longer than `keep_alive(Secs)`, which must get keep-alive comments, on a server with `keep_alive(1)`;
  - a client that hangs up mid-stream, which must end the stream quietly;
  - a stream further behind than the bridge keeps changes, checked on the bridge's own predicates, as it can't be timed reliably over a socket;
  - a `SendMessage` past `max_tasks`, a body over `max_body`, a large body refused, and an `a2a_ask/2` that times out;
  - parts with fields of the wrong type, and text kept as it was sent; a media type the card's input modes don't name, and one with parameters and other case that they do;
  - the ids of a task's messages, through `a2a_message_id/1`;
  - a crashing goal, which must end `failed`, what it raised printed on the server and not sent;
  - a request the bridge fails, an internal error over both bindings;
  - tasks kept apart per caller;
  - `GetTask` answered while a blocking `SendMessage` waits;
  - streams read to their end: one that completes, one that asks and its answer, one cancelled, and subscriptions, one to a task waiting for input kept open till its answer ends it.

Step 3's are in `tests/misc/a2a_client.sh`, against the server of step 1 and stub `http_server/2`s, one of them over `https`, that send what the server never does:
- the card's fields, a trailing slash, and a revalidation answered 304;
- caching: a max-age asked for once, a max-age used up by `Age`, and a 304 with no `Cache-Control`;
- a card with no interface for 1.0, a 0.3 card with its `url`, a card with no name or skills, one that isn't JSON, and one not found; the documentation and icon URLs, `extendedAgentCard`, and the token server's `securitySchemes`;
- a task with no `contextId`, a part that isn't text, a card whose only interface URL has no scheme, one whose URL holds CR and LF, and a token refused for an `http` endpoint, or one with no scheme, of an `https` card;
- an `https` card URL redirected to `http` refused, directly and through `http` back to `https`, one redirected to `https` followed, a redirect loop refused, and credentials in the URL kept on a redirect to the same origin;
- a time limit that runs out while a reply is parsed raised as itself, not as a reply that isn't JSON, and a card or request that isn't UTF-8 taken as not JSON;
- each kind of part sent and given back, `url` and raw bytes among them, with their options, and a tenant sent with each request;
- an asking task continued by its ids, a `return_immediately(true)` task read with `GetTask` and cancelled, a cancel's history cut, and the errors of an unknown task, a missing token and a refused connection;
- replies that A2A doesn't allow, a negative state, an HTTP error, a JSON-RPC error sent with a 400, and a gateway's error body sent with a 401;
- streams that complete, ask and fail, one that waits for authorization and goes on, one that ends there, and odd framing: CRLF lines, lines ended by CR alone, given as they come, comments, split data lines, fields with no space, events with no data and events with empty data;
- an `error` event, a stream cut short, and an error before a stream begins;
- 3000 events read with flat frames, and 2000 chunks put back together, catch-up included;
- the actor: an ask answered by its id, from the caller and from another, two callers in contexts of their own, a caller that gives up and the task it left cancelled, even when its next call raises, a second answer refused, a task being answered not counted by `keep(1)`, an answer that raises putting its task back, but not one the agent says has ended, with -32004 or -32602, and one refused while it works kept, a task a message answer names cancelled by stopping, the task answered and the task named by a message reply given up on cancelled, the tasks cancelled by stopping (waiting, answered badly, and asked by a call in flight), `keep(1)`'s cancels, `monitor(Ref)`, a linked actor's failure and an exit signal stopping it with its tasks cancelled, an exit signal `true` ignored, `link(true)` ending it with its starter, and a task waiting for authorization left to go on;
- the tool: its name, description and schema, `mcp:listed/3`, each kind of reply through `llm`'s tool runner, files among them, a task that asks or waits for authorization, or that a message names, cancelled, and the agent's error given as an atom.

Step 4's HTTP+JSON binding is in `tests/misc/a2a_rest.sh`, against servers with each set of bindings and a stub that sends what they never do:
- the card's interfaces for each `bindings(Bs)`, and the option's errors;
- each path and method, `HEAD`, the query's fields, their last value, empty values and a status by number, ids percent-encoded, a server path clients encode, and the 404s and 405s;
- each error with its HTTP status, gRPC status and reason, a body that isn't JSON or isn't an object, and the version check, its header missing or empty;
- streams of bare events, subscriptions by `GET` and `POST`, errors before a stream, and an error event as the server writes it;
- the `Host` rule, `Origin`, tokens, `max_body`, a missing length and `max_tasks`, and callers kept apart;
- the calling side against an HTTP+JSON server: each predicate, the actor and the tool; the interface chosen in the card's order; the tenant and ids encoded in the path; and errors with a reason A2A doesn't name, plain HTTP errors, replies that aren't JSON, and stream errors, one with no code among them.

The limits each caller has are in `tests/misc/a2a_limits.sh`: with one caller at its limit of running tasks, requests, push senders, finished tasks or contexts, another's are untouched, nor do requests with no valid token take a caller's place.

Push notifications are in `tests/misc/a2a_push.sh`, against webhooks that `http_server/2` serves:
- each config method over both bindings, their errors and length limits, and configs in a message, the inline config over the cap among them;
- what each webhook gets: the task as it was when its config came, then each change; a config replaced on a running task and on an ended one while its sender is busy, a config deleted, and one made on a task that has ended;
- headers, retries, redirects not followed, a webhook that fails each time and one that is gone, and no thread left behind;
- the cap on senders, a continuation refused with 503 when it would start one more, a finished task kept while its sender runs, `https`, and an address refused at connect.

The extended card is in `tests/misc/a2a_card.sh`:
- the option's errors, and the public card's `extendedAgentCard`;
- the card over both bindings, `HEAD`, `Cache-Control` and `Vary`, a missing or wrong token, and `UnsupportedOperationError` without the option;
- a goal giving two callers their own cards, failing for a third, raising for a fourth, giving a fifth a term that isn't a card, and raising an A2A error with an atom for a sixth;
- the calling side over each binding, an agent with no extended card, with and without a token, and the errors.

Signed cards are in `tests/misc/a2a_sign.sh`, with `ecdsa_sign/4` and `json_canonical//1` in `tests/sundry`:
- the options' errors on both sides, a key that isn't hex among them;
- the signatures in each form, their headers, P-521's among them, and an ETag that stays the same;
- `keys(Keys)`: each of three keys, both, a `kid` or curve or key that doesn't match, no keys listed, an unsigned card, and no `keys` at all; the extended cards, a card given and a goal's, and one refused where the public card verifies; a message sent;
- the card altered on its way: its text, its signatures dropped or garbled, 0.3 fields added, fields at their defaults added, a key the schema hasn't in a security scheme and empty fields the SDK's form leaves out, neither read; each signature alone; and one labelled ES384 made with a P-256 key;
- an RSA key: its signatures, a card under RS256, RS384 and RS512, and ones altered, with another key, or whose `alg` isn't what made them, `none` and an HMAC by the public key among them;
- a card signed over the Python SDK's form (its `_canonicalize_agent_card`, with `cryptography` doing what PyJWT does), as its server serves it with its 0.3 fields, verified and read without them.

Gateways from groups are in `tests/misc/a2a_groups.sh`, node A with two gateways and peers B, C and D in processes of their own: B and A trust each other, A restricts C, and D restricts A:
- the options' errors, and `a2a_forward/2,4`'s; a call before `node_start/1`, and a pool with no member;
- a member on A and one on B; Info naming the task, its context and the caller; `reject`, `error(E)` and an answer that can't be read;
- a busy member passing the call on, ten times, and all busy; two members both taken over 20 tasks; a member gone after `pg_leave/2`;
- a member that crashes, ending the call without its being retried, over twenty groups so that some calls start at it; one that never answers, past `member_timeout(2)`;
- a member leaving during a call, which it still answers; `CancelTask` during a call, the member seeing its caller killed and taking the next task;
- C's member listed but never called, D's refusing the call and the next member taking it, ten times so that some calls start at D's; a message larger than B takes going to A's member, and with B's alone failing as too large; `a2a_forward/4` outside a task;
- the pool's card unchanged as members join; B killed during a call, which ends it, and its members dropped.

Member tools and live cards are in `tests/misc/a2a_member_tools.sh`, node A with three gateways and a scripted model, and peers B, which A trusts, and C, which A restricts:
- the errors of `group(G)` in Tools and in a card's skills, and in an extended card's;
- group entries with no members failing at once, the model not asked;
- the live card: its skills with no member, one, and sixteen, fourteen on A among them; its ETag kept across two GETs, 304 for `If-None-Match`, changed by a new card, kept as a replica joins and leaves, changed as the last of a card leaves; a skill's name, description, tags and examples; a name clash with a tool and between cards, a name made from `plan trip!`; cards that give no tool, C's member's card never shown;
- schemas that give no tool: not for an object, not JSON, a term holding a non-JSON value or a partial list; a card holding a variable still a tool;
- calls: the model's arguments reaching the member, its answer reaching the model; a busy replica passing the call on, the calls going on till one starts at it; arguments that don't fit the schema never reaching the member; `error(full)`, a crash, a silent member past `member_timeout(2)` and a member leaving after the task began, each reaching the model as `a2a_member(Tool, Why)` naming no node; B's member called; C's member no tool; the next task's tools without the member that left;
- a signed live card verified through `a2a_card/3` before and after a member joins, its ETag kept between changes and as a replica joins and leaves, so not signed again, where there is TLS.

**By hand, outside the tree**, as websocat and Autobahn were for WebSockets. None of these go in CI.
- **The A2A TCK** (github.com/a2aproject/a2a-tck) needs Python 3.15 or later; a venv and `pip install -e .` do what uv would. Run it as `./run_tck.py --sut-host http://127.0.0.1:9999 --transport jsonrpc --level must`. It reads the card and tests the interfaces the card declares.
  - Its SUT does what the TCK's scenarios say for each prefix of a message's id. Here that is a goal on `a2a_message_id/1`, served with `path('/')` and `url("http://127.0.0.1:9999")`, as the TCK's clients add a slash to the interface's URL (a2a-tck #262 and #263), and with `push([addresses([global, loopback])])`, as one check names example.com and the others the TCK's own webhook.
  - Run at its commit 5e6f37c, at `must`: JSON-RPC passes 77 and fails 3, HTTP+JSON passes 78 and fails 1. DM-MSG-001 fails on both; see decision 6. CORE-HIST-002 and PUSH-CREATE-001 fail on JSON-RPC as its client sends `history_length` and `task_id`, where the spec says JSON uses camelCase (a2a-tck #242 and #264), and the push checks after them are skipped.
  - At `should`, HTTP+JSON's replies are `application/json`, where 1.0.1 says `application/a2a+json` SHOULD be used for requests and responses. Every `may` check passes.
  - Skipped: gRPC; the extended card, as the TCK sends no token (decision 19); and a required extension, which a card here can't declare.
  - Fixed after the first run: a subscription to a task waiting for input (decision 24), and media types (decision 26).
- **The A2A Inspector** (github.com/a2aproject/a2a-inspector) is an interactive validator, a Go binary that needs Go 1.26.10 or later to build.
- **The calling side** is checked against a sample agent of the Python SDK.
- **HTTP+JSON** was checked both ways against a2a-sdk 1.1.0: its client, forced to `HTTP+JSON`, against `a2a_serve/3`, and the calling side against its REST server, with and without a tenant.
- **The extended card** was checked both ways against a2a-sdk 1.1.0 over each binding: its client against a card given, a goal's card, a caller with none and a missing token, and the calling side against its server with an extended card, with none configured, and with the capability off.
- **Signed cards** were checked both ways against a2a-sdk 1.1.0's canonical form, its `_canonicalize_agent_card` run as published, with `cryptography` doing what PyJWT, which wasn't installed, does: its verifier's steps on cards `a2a_serve/3` signed, with non-ASCII text, no skills, two keys, the wrong key, and a struct's integers and astral keys; and the calling side on cards signed as its signer signs them and served as its server serves them, with and without 0.3 fields, and with a struct's integers and astral keys.

## Order of work

**Done on main** in v4.1.10 to v4.1.12, and merged into `nodes`:
- `http_spawn/2`, with the handler option `spawn(Options)` and the server option `max_spawned(N)`;
- `http_stream_reply/2`;
- streaming reads of chunked bodies in `http_open/3`.

`library(mcp)`'s HTTP side answers each POST on a thread of its own with `http_spawn/2` too, and takes `max_spawned(N)`, so one slow tool call no longer holds up its server; a change of its own, apart from the bridge.

**To do, on `nodes`**, since the bridge needs `library(llm)`'s tool loop and `library(mcp)`'s request handling, which are there:

1. **`library(a2a)`'s server over JSON-RPC.** Built, and run against the TCK (see *Testing*):
   - the bridge actor and its table;
   - `SendMessage` (blocking, and with `returnImmediately`), `GetTask`, `ListTasks` and `CancelTask`;
   - the card at the well-known path;
   - bearer tokens, the version check and `max_body(Bytes)`;
   - the waiting of *How a waiting request hears from its task*, cancelling, `max_tasks(N)` and `ask_timeout(Secs)`;
   - both agent forms, with `a2a_ask/2` and a context's history;
   - the tests in the tree, then the TCK at the `must` level.
2. **Streaming:** `SendStreamingMessage` and `SubscribeToTask`, with keep-alive comments. Built, and run against the TCK.
3. **The calling side:** `a2a_card/2`, `a2a_send/4`, `a2a_get/3`, `a2a_cancel/3`, `a2a_stream/4`, `a2a_actor/2` and `a2a_tool/2`, tested against the server of step 1, then against the Python SDK's sample agent. Built and tested in the tree, and against the SDK's sample agent.
4. **Later, each on its own:**
   - the HTTP+JSON binding (the same handlers behind other paths). Built, on both sides, and checked against the SDK both ways;
   - push notifications. Built, with `address_filter(Filter)` for `tcp_connect/3` and `http_open/3`, and `ip_class/2`, on main first. Checked against the SDK's client over both bindings, and each POST read as a `StreamResponse` by its protobuf parser;
   - the extended card. Built, on both sides, and checked against the SDK both ways;
   - signed cards, with JCS and signing done on main first. Built, on both sides, and checked against the SDK's canonical form both ways.
5. **Gateways from groups** (*Gateways from groups*):
   - step 1, the call, pools and goal routing: `group(Group)`, `a2a_forward/2,4` and `member_timeout(Secs)`. Built, tested by `tests/misc/a2a_groups.sh`;
   - step 2, model routing and live cards: `group(Group)` in `tools(Model, Tools)` and in a card's skills. Built, tested by `tests/misc/a2a_member_tools.sh`.

## Decisions

1. **Which versions.**
   - Option: 1.0 only. Clients sending no version header get `VersionNotSupportedError`, as the Python SDK's server does by default.
   - Option: also a 0.3 interface, a second encoder and decoder.
   - Suggested: 1.0 only. Accept `1.0` and `1.0` with a patch number; refuse other minors, as the spec asks, though the SDK's server checks only the major.
2. **Binding first.**
   - Option: JSON-RPC, which reuses `library(mcp)`'s request handling.
   - Option: HTTP+JSON, which needs no envelope.
   - Suggested: JSON-RPC.
   - Settled: JSON-RPC first; HTTP+JSON followed in step 4.
3. **Requests that wait** (*Threads and requests*).
   - Option: `workers(N)` in `http_server/2`.
   - Option: `http_spawn/2`.
   - Settled: `http_spawn/2`, built in v4.1.10.
4. **A thread per task.**
   - Option: each task actor gets its own thread, capped by `max_tasks(N)`.
   - Option: task actors share the bridge's thread, which one model call would then block for all of them.
   - Suggested: a thread per task.
5. **Follow-ups in the model-plus-tools form** (*Conversations*).
   - Option: a task per turn, with the context's history.
   - Option: a task per conversation.
   - Suggested: a task per turn.
6. **Task or message** for replies (*Conversations*). Suggested: always a task.
    - The TCK's DM-MSG-001 needs a reply that is a message, as its SUT gives for one message id; a goal here can't give one, so it fails. Option: a predicate with which a goal replies with a message and no task, as the SDK's executor may.
7. **One agent per gateway, or many.**
   - Option: one agent per gateway, its skills drawn from groups.
   - Option: an agent per tenant or path.
   - Suggested: one per gateway.
   - Built: one per gateway (*Gateways from groups*).
8. **Finished tasks and idle contexts.**
   - Option: in memory, with a cap and an age.
   - Option: on disk, as SQLite, so they survive a restart.
   - Suggested: in memory first.
9. **Signed cards.** Leave them out of the first steps, and pick an option from *What Trealla has, and what it lacks*, 1, when they're wanted.
   - Built: the C builtin, in TLS builds. The FFI to libcrypto and signing outside tpl remain options, the second for a card served as given.
10. **Where it lives.**
    - Option: a new `library(a2a)`, beside `library(mcp)`.
    - Option: inside `library(actors/webnodes)`.
    - Suggested: `library(a2a)`, on `nodes`, with its `library(http)` groundwork on main.
11. **When `max_tasks` is reached** (*Threads it takes*).
    - Option: HTTP 503 with `Retry-After`, as the server's `max_spawned(N)` answers.
    - Option: a task that ends `rejected` at once. That tells the client this task was refused, not that the server is busy.
    - Option: JSON-RPC's -32603, internal error.
    - Suggested: 503, which says to try again later, as the server already does.
12. **Which bindings a server speaks** (*HTTP+JSON*).
    - Option: both, JSON-RPC listed first, so a client that speaks either finds one, and the SDK's client, which takes JSON-RPC unless told otherwise, gets it.
    - Option: JSON-RPC only unless asked, which keeps the paths a server answers to fewer.
    - Built: both, with `bindings(Bs)` to choose.
13. **How a push reaches only public addresses** (*Push notifications*).
    - Option: `address_filter(:Filter)` in `tcp_connect/3` and `http_open/3`, with `ip_class/2`, as SWI-Prolog added them in December 2026, on main. The filter sees each address before connecting, so the check can't be raced.
    - Option: a POST of the bridge's own, resolving the name, checking each address and connecting to it by address.
    - Option: check the name's addresses when the config is made, and trust them after. DNS rebinding gets past that.
    - Built: the first, with the check when the config is made as well, so the client hears of a bad URL at once.
14. **Configs with the same id.**
    - Option: replace it, as the SDK does.
    - Option: refuse it. A2A has no error for that, and 0.3's `Set` became `Create` in 1.0, which hints at refusing.
    - Built: replace, so a client that sends the same config with each message doesn't pile them up.
    - How: first by stopping the config's follower and starting another, which sent the task afresh. Review found that this lost a finished task's last changes, and let two POSTs to one webhook race. Now the config changes in place, and its sender goes on from where it was.
15. **When a webhook's notifications stop.**
    - Option: at a terminal status, going on past `input_required`.
    - Option: where a stream stops, at `input_required` too.
    - Built: the first.
    - And on failure. Option: at the first change that can't be delivered, as first built. The spec allows stopping only after a set number of failures in a row, and the SDK sends every change. Option: never, sending each change once whatever became of the last. Built: a change that fails is passed over, and after 3 in a row only the task's last is tried.
16. **Retries.**
    - Option: none, as the SDK has it.
    - Option: a few, backing off, for failures another try may mend.
    - Built: the second, `retries(N)`, 3 unless given, while a webhook's last POST succeeded, so a webhook that is down holds up the task's others less.
17. **How POSTs are scheduled.**
    - Option: a follower for each config, as first built. Review found nothing bounded them: they outlived their tasks, and a client could fill the server's threads and streams.
    - Option: a follower for each config, with a cap across the server. No webhook holds up another, at up to `configs(N)` times the threads.
    - Option: one sender for each task, posting to its configs in turn, with at most `max_tasks(N)` of them.
    - Built: the third. A slow webhook holds up its task's others; see *Threads*.
    - How the sender hears of a config changed: first by a message from the bridge with each change, carrying the task for a new one. Review found that these piled up, a whole task each, while a POST was on its way, and that a POST being retried went on to a config deleted or replaced. Now the sender asks the bridge for the configs before each POST and each retry, and the bridge keeps at most one copy of the task for each config the sender hasn't seen.
18. **A finished task with notifications still to send.**
    - Option: dropped by `keep(N, Secs)` like any other, as first built. Its sender then lost the changes it hadn't sent, the last one too.
    - Option: kept while its sender runs, outside `keep`'s count.
    - Built: the second.
19. **Who may get the extended card** (*The card*).
    - Option: refuse `extended_card(Card)` without `token(T)` or `tokens(Ts)`, as the spec says the operation must ask for authentication.
    - Option: serve it to anyone the server lets in, as the SDK's server does, leaving authentication to whatever is in front of it, such as a proxy.
    - Built: the first, raising `existence_error(option, token)`. Without a token there is no caller to tell from another, and anyone on the host could read it.
20. **What the calling side does with the extended card** (*The card*).
    - Option: give it, and go on calling by the public card, as built.
    - Option: keep it for each token, and call by its interfaces, as the spec says a client should replace the public card with it for the authenticated session.
    - Built: the first. A server built here lists the same interfaces in both; another's may not, and the public card's still work.

21. **Signing a card whose URL comes from the request** (*The card*).
    - Option: require `url(URL)` with `sign(...)`, raising `existence_error(option, url)`.
    - Option: sign each card as it is served, with the URL from `Host`. Anyone who can reach the server could then have it sign a card naming their own endpoint.
    - Option: sign the card without its interfaces. A2A's payload is the whole card.
    - Built: the first.
22. **Which canonical form is signed** (*The card*).
    - Option: section 8.4's only. The SDK's verifier then refuses a card with non-ASCII text or an empty required field.
    - Option: the SDK's only. A verifier that follows the spec then refuses those cards.
    - Option: each form that differs, a signature over each, as both verifiers accept a card if any signature is good.
    - Built: the third. A card served with a token has at least two forms, the SDK's leaving out its bearer requirement's empty scopes; the calling side tries each.
23. **What the calling side does with a card that keys(Keys) doesn't verify** (*The card*).
    - Option: raise `permission_error(trust, a2a_card, URL)`, as built.
    - Option: fail, or give the card marked unverified.
    - Option: a hook that decides, as the SDK's `signature_verifier` is.
    - And which card it gives: the card as served; the spec's form whatever signature verifies; or, as built, the form the signature that verified is over. Keys come as `Kid-Key` pairs; `jku` isn't fetched, as a key the card names is only as good as the card.
24. **A subscription to a task already waiting for input** (*Streams*).
    - Option: end it after its first event, as first built, as a stream ends when its task asks.
    - Option: keep it open till a change ends it, as the SDK's server does, and as the TCK's STREAM-SUB-002 checks: the spec says `SubscribeToTask` serves any task not yet ended.
    - Built: the second.
25. **How a goal reads a message's id** (*Conversations*).
    - Option: `a2a_message_id/1`, the id of the message the task last took, the first or `a2a_ask/2`'s answer, as built.
    - Option: the whole message, its metadata, extensions and the tasks it refers to as well, as the SDK's executor gets it.
    - Option: none. The TCK's SUT can't then be written, as its scenarios go by the message's id.
26. **Media types the agent takes** (*The Agent Card*).
    - Option: any part, as first built and as a2a-sdk 1.1.0 takes them.
    - Option: refuse a part whose `mediaType` the card's input modes don't name with `ContentTypeNotSupportedError`, as the SDK's main branch does and the TCK's CORE-SEND-003 checks. A part that names none is taken, and so is any part when the card names no modes.
    - Option: refuse only when the card was given `input_modes(Types)`, as its default, `text/plain`, wasn't chosen.
    - Built: the second. An agent that takes files names their types in `input_modes(Types)`.
27. **How a task reaches a member** (*Gateways from groups*; refines decision 7).
    - Option: a pool, `group(Group)`. Every task goes to one member of one group, with no model.
    - Option: a goal routes. `goal(G)` picks a group from the parts, or asks the client with `a2a_ask/2`, and calls `a2a_forward/2`.
    - Option: a model routes. `group(Group)` entries in `tools(Model, Tools)` give a tool for each distinct member card.
    - Option: a new agent form, `groups(Model, Groups)`, for the model's case.
    - Option: the client names the skill, as `"skillId"` in the message's or `SendMessage`'s metadata, a first data part, or an A2A extension. A task naming none, or one not on the card, is rejected listing the ids, asked which, or given the first skill.
    - Option: an agent card per member, under a tenant or a path, so that the client routes.
    - Suggested: the first three. A2A leaves the choice to the agent, a skill named in metadata is a convention generic clients never send, and cards per member would come and go with members while tenants aren't served.
    - Built: the first three.
28. **What the card says as members join, leave and die** (*The card*).
    - Option: fixed, built and signed once at start from `card(Card)` or the default.
    - Option: live, its skills read from member cards at each GET, signed again only when they change, the last signed card kept for each server.
    - Option: live, rebuilt when `'$pg'` reports a change. That needs a subscription `'$pg'` doesn't offer.
    - Option: live, signed at each GET. The ETag would then change every time.
    - Option: live, with `sign(...)` refused.
    - Option: a snapshot at start. It usually lists none, as peers' members come with the nodeup sync.
    - Option: for a live card, a shorter max-age and a hash of the skills as semver build metadata.
    - Suggested: fixed unless the card's skills name `group(Group)`, as the tools form's default would when Tools has group entries; then live, signed on change, with max-age 300 and the version as given.
    - Built: as suggested. A pool's card is fixed, and a live card is kept for each server as last served, so a replica joining or leaving changes nothing.
29. **What a member card says** (*Gateways from groups*).
    - Option: a property list, `[name(N), description(D) | schema(S), tags(Ts), examples(Es)]`, with other elements left for other readers.
    - Option: `skill(Id, Name, Description, Tags, Examples)` as `card(...)` takes it, or `skill(Id)`, with a schema beside it.
    - Option: `tool(Name, Description, Schema)`.
    - Option: the group is the skill, whatever the card.
    - Option: nothing, as the gateway never reads it.
    - Option, for a card that is `[]` or not understood: left out, or a generic tool named after the group with the message schema.
    - Suggested: the property list for member tools and live skills, with other cards left out; pools and `a2a_forward` read no cards, as built. A Card is shared by every reader of a group, and a list lets each take its own keys.
    - Option, for caps: at most 64 distinct cards and 4096 characters a description, or none.
    - Built: the property list, other cards left out, a schema needing to be for an object, and no caps.
30. **Replicas and name clashes** (*Gateways from groups*, step 2).
    - Option: members with equal cards are one tool. Different cards with one name get `_2`, `_3` in standard order.
    - Option: one tool per name, with its first card's description and schema.
    - Option: one tool per member, its name made unique with a suffix.
    - Suggested: the first. A call then goes only to members whose schema the model saw, and the list doesn't grow with replicas.
    - Built: the first, a static tool's name taken too.
31. **Which member takes a call.**
    - Option: a random start, then the rest in order, from `random_integer/3`, as tpl has no `random_member/2` or `random_permutation/2`.
    - Option: the first in standard order.
    - Option: round robin, with a counter for each group.
    - Option: this node's members first.
    - Option: the member with the fewest calls in flight from this gateway.
    - Option: a pick goal, `call(P, Members, Pid)`.
    - Built: a random start. It keeps no state and spreads load; a goal wanting another policy can call `pg_members/2` and `actor_call/4` itself.
32. **When to try another member.**
    - Option: only after `existence_error(actor, _)` or an `error(busy)` answer.
    - Option: never.
    - Option: also after a member dies mid-call, so each request is delivered at least once.
    - Option: also after a timeout.
    - Option: a separate start call, retried on a refusal or on no answer in 5 s.
    - Built: the first, a node refusing a message larger than its `max_message_size` counting as never reached. Only then can the first member not have acted.
33. **Which nodes' members a gateway takes.**
    - Option: every member `pg_members/2` gives, including restricted peers whose list names `'$pg'`. Their calls time out, as their replies to a Pid are dropped.
    - Option: this node's members and trusted peers'.
    - Option: a `nodes(Patterns)` option.
    - Option: a relay through a registered name that the peer's list allows.
    - Option, for reading a peer's level: the internal `webnodes:level_of/2`, or an exported `node_level/2`.
    - Built: this node's and trusted peers', read through `level_of/2` and pinned by `tests/misc/a2a_groups.sh`. A restricted peer can't answer a task's Pid, and shouldn't write onto the public card.
34. **What a pool member gets and answers** (*Gateways from groups*).
    - Option: `a2a(Group, Parts, Info)`, answered by `reply(Parts)`, `reject(Parts)` or `error(E)`.
    - Option: Parts alone, with `a2a_actor/2`'s answers taken too, so that a proxy for a remote A2A agent can join as it is.
    - Option: the tool convention. Text parts go as `{"message": Text}` and a data object as the arguments, and the result is the reply, as `a2a_tool/2` maps the other way.
    - Option: also `ask(Parts, Cont)` for `input_required`, answered by a second call to the same member.
    - Option: also status messages and artifacts sent to the task's Pid during the call, relayed with `a2a_status/1` and `a2a_artifact/3`.
    - Option: a full protocol, with a member runtime `a2a_member/1,2`, a worker per task, and asks as calls back.
    - Option: pull, where each event answers a call from the task.
    - Option, for Info: `task(Id)`, `context(Ctx)` and `caller(Caller)`; also `from(Pid)`, which From already holds; or nothing.
    - Built: `a2a(Group, Parts, Info)` with task, context and caller, answered by `reply`, `reject` or `error`; asks, status and artifacts can come later, one at a time. Each answer maps onto an ending A2A has, `actor_call/4` is all it needs, and only Caller and Ctx together name a conversation. Caller shows the operator's caller terms, `local` or `default` unless `tokens(...)` names them, to members on trusted nodes.
35. **What a member tool's call carries** (model routing, step 2).
    - Option: the model's arguments, as an MCP tool with goal `actor_call(Name@Node)` gets them, answered by text, JSON or `error(E)`.
    - Option: the pool's `a2a(Group, [data(Args)], Info)`, answered as a pool member answers.
    - Option: `a2a(Args, Info)`, with Info turned on by a card property.
    - Option, for what comes back: the result only; or `reply(Result, Artifacts)`, its artifacts emitted on the task; or every result also an artifact.
    - Suggested: the model's arguments, and the result only. One member then serves `mcp_serve/3` and this gateway alike.
    - Built: as suggested, `error(busy)` passing the call on as for a pool.
36. **Member errors as clients and models see them.**
    - Option: as `actor_call/4` raises them, naming the Pid as `Id@Node`.
    - Option: mapped to `a2a_member(Group, Why)`, Why being `none`, `busy`, `too_big`, `timeout`, `ended`, `bad_answer` or `error(E)`, with a failed task's text naming none of these.
    - Built: mapped. A Pid leaks the cluster's layout, which is why task ids aren't Pids. The text for `error(E)` first repeated E, but a member's E is often an error it caught, so now E is only printed on the server.
37. **No member to take a task.**
    - Option: fail the task at once.
    - Option: wait up to `wait(Secs)`, reading the groups again.
    - Option: for a pool, answer 503 before the task is made.
    - Option: reject the task.
    - Option, for a model left with no tools: call it without tools. Some servers refuse `"tools": []`.
    - Built: fail at once. Having no member is the cluster's state, not a refusal, and `'$pg'` gives no notice to wait on.
38. **How CancelTask reaches a member.**
    - Option: the member monitors the Pid in From.
    - Option: Info carries `from(Pid)`.
    - Option: the task actor's cleanup sends the member a cancel message.
    - Option: the gateway kills the member.
    - Option: a worker per task, which the gateway kills.
    - Built: the monitor. It covers every way a task ends, the gateway's node going down included, and a member serves other tasks too.
39. **Where the call to a member lives.**
    - Option: `a2a_forward/2,4` in `library(a2a)`.
    - Option: a general call to a group member in `library(actors/webnodes)`.
    - Option: nothing new, users writing `pg_members/2` and `actor_call/4` themselves.
    - Option, for `library(actors/webnodes)`: loaded by `library(a2a)` always, or when a group is named; or never, its groups read only where it is loaded already.
    - Option, for the member-tool builder of step 2: exported for goal agents and `mcp_serve/3`, or kept internal.
    - Built: `a2a_forward` in `library(a2a)`, which never loads webnodes: without it no node can have started, so a group has no members, and nothing is loaded from a task's thread. Answers and failover are A2A's.
    - Built, for step 2: internal. Member tools are made only from `tools(Model, Tools)`'s group entries.
40. **Whose tasks a limit counts** (*Threads it takes*).
    - Option: the server's, as first built. A caller with `max_tasks(N)` tasks waiting for input got every other caller 503, and N quick tasks dropped another's finished ones.
    - Option: the server's, with a second, lower limit for each caller. A few callers together still shut out the rest, and it is one more number to choose.
    - Option: each caller's. The server's total is then N for each caller, and the callers are a list the operator writes.
    - Built: the third, for `max_tasks(N)`, its push senders, `keep(N, Secs)`'s tasks and contexts, and `max_spawned(N)`. A server without `tokens(...)` has one caller, so its limits are what they were, but for requests with no valid token, which `max_spawned(N)` counts apart.
    - Refusing one request too many once held up all the others, as `http_server/2` read the refused body in its loop for as long as the client went on sending. It now does that on a thread, for 5 seconds at most.

## Spec points

**Settled by `a2a.proto` and the Python SDK**, where the prose spec contradicts itself:
- **Method names.** JSON-RPC method names are the PascalCase operation names (`SendMessage`). One example in the spec's section 9.3 shows `category/action`. The SDK's 1.0 server accepts only the PascalCase names unless built with 0.3 compatibility.
- **Version header.** Clients send `A2A-Version: 1.0`. The spec's examples in sections 9.2, 10.2, 11.2 and 14.2.1 show `0.3`, and the one in 6.4 answers `0.5` with a list holding only `0.3`; all are stale.
- **`SendMessage`'s result** is wrapped, as `{"task": ...}` or `{"message": ...}`. `GetTask` and `CancelTask` return a bare task.
- **Enums** are spelt as in the proto: `TASK_STATE_COMPLETED`, `ROLE_USER`. The spec's prose still says "input-required" in places.
  - The SDK reads an unknown enum value as `..._UNSPECIFIED`.
  - The bridge refuses one instead, with -32602.
- **Fields.** A task has no `extensions` field, and an artifact update has no `index`. A status update has no `final`.
- **Streams.** Read in the SDK's main branch, not its 1.4.1 release:
  - an error before the first event is a plain JSON-RPC response, with HTTP 200;
  - one during a stream is `event: error` with a JSON-RPC error as its `data`, and ends the stream;
  - each other event is a `data:` line alone, with no `id:` or `event:`;
  - `SubscribeToTask` on a terminal task is `UnsupportedOperationError`, as the proto says;
  - the server ends a stream on `TASK_STATE_INPUT_REQUIRED` as well as on the terminal states, though the spec names only the terminal; it does not end one on `TASK_STATE_AUTH_REQUIRED`;
  - its client yields every event it is given, and stops only when the stream closes or a `message` event comes.
- **Errors** over JSON-RPC go with HTTP 200, with `data` as a list holding one `google.rpc.ErrorInfo`.
- **Errors over HTTP+JSON** are `google.rpc.Status` as JSON, as *What's new in v1* says and the SDK sends, though one example in section 6 shows `application/problem+json`. The SDK's client maps them back by the first `ErrorInfo`'s reason.
- **`SubscribeToTask` over HTTP+JSON** is `GET` in the proto, but the SDK's client POSTs, and its server takes both.

**Still open:**
- Which backward-compatible card fields the SDK adds when it serves a card, as 0.3 clients may look for them. That matters only if 0.3 is served.
