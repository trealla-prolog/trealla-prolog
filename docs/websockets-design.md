# Design: library(http/websocket)

WebSockets (RFC 6455) for Trealla, as a client over `http_open/3` and as a server over `http_switch_protocol/2`, `ws://` and `wss://`. Built as planned, in `library/http/websocket.pl` and `src/bif_websocket.c`; where the build differs, this says what was built.

## Aims

- **Call-compatible with SWI-Prolog's library(http/websocket).** Its eight exports, their arities and options, and every message term `ws_send/2` takes. A program ports by changing the lines that touch SWI's dicts, nothing else.
- **Correct by the RFC**, including where SWI isn't:
  - a random client key, where SWI's is fixed;
  - mask keys from the system's entropy source (`getentropy`), where SWI uses `random/1`;
  - reserved bits refused, where SWI passes them through.
- **No extensions.** permessage-deflate (RFC 7692) is not offered, so any frame with a reserved bit set is a protocol error.
- **Every build with sockets.** SHA-1 is built in (`sha_hash/3`) and `crypto_n_random_bytes/2` needs no TLS, so `ws://` works without TLS and `wss://` wherever `https` does. WASI has no sockets, so only `ws_open/3` over other streams.

## The API

| Predicate | As in SWI | Trealla |
|---|---|---|
| `http_open_websocket(+URL, -WS, +Options)` | yes | `ws`/`wss` URLs become `http`/`https` for `http_open/3` |
| `http_upgrade_to_websocket(:Goal, +Options, +Request)` | yes | Goal runs in its own thread (see Concurrency) |
| `ws_send(+WS, +Message)` | yes | also takes the option-list message `ws_receive` returns |
| `ws_receive(+WS, -Message)`, `ws_receive(+WS, -Message, +Options)` | yes | Message is an option list, not a dict |
| `ws_close(+WS, +Code, +Data)` | yes | skips data messages while waiting for the close reply |
| `ws_open(+Stream, -WS, +Options)` | yes | WS is Stream itself, marked as a WebSocket |
| `ws_property(+WS, ?Property)` | yes | `subprotocol(P)`, plus `mode(M)` |

### Messages received

SWI returns `websocket{opcode:O, format:F, data:D}`. Trealla has no dicts, so `ws_receive` returns an option list with the same keys, in a fixed order:

```prolog
[opcode(text), format(string), data("hello")]
[opcode(binary), format(string), data(Bytes)]                % a string of chars 0..255
[opcode(text), format(json), data(JSON)]                     % with format(json)
[opcode(text), format(prolog), data(Term)]                   % with format(prolog)
[opcode(pong), format(string), data(D)]
[opcode(close), code(1000), format(string), data("bye")]
[opcode(close), data(end_of_file)]                           % the peer went away without a close
```

`format(json)` and `format(prolog)` apply to text messages only; binary is always a string.

A close with no payload, which a browser's `ws.close()` sends, is reported as `code(1000)` with `data("")`, as SWI does. The RFC's name for this case is 1005, which may not be sent, so the echo carries no payload.

`Msg.opcode == close` ports as `memberchk(opcode(close), Msg)`. `ws_send/2` accepts the same list, so SWI's echo loop ports with one changed line:

```prolog
echo(WS) :-
	ws_receive(WS, Msg),
	(	memberchk(opcode(close), Msg)
	->	true
	;	ws_send(WS, Msg),
		echo(WS)
	).
```

A ping is answered with a pong carrying the same data, and `ws_receive` then waits for the next message, as SWI does. Pongs are returned to the caller.

### Messages sent

As in SWI: `text(T)` and `string(T)` (written with `~w`), `binary(B)` (text whose codes are all 0..255, else `type_error(byte, Code)`), `prolog(T)` (written with `~k` and ` .`), `json(J)`, `close(Code, Text)`, `ping`, `pong`, `ping(Data)` and `pong(Data)`. Each message is one frame with FIN set. Anything else is `type_error(websocket_message, M)`.

Control frames are limited to 125 bytes of payload. So the data of `ping/1` and `pong/1` may be at most 125 bytes, and the text of `close/2` at most 123. Longer is `domain_error(websocket_control_payload, Data)`. The server guard's close reason is the error's message, as `print_message/2` words it (SWI uses `message_to_string/2`), of any length, so it is cut to 123 bytes, at a character boundary. Errors from the C reader and writer are raised again with `ws_receive/3` or `ws_send/2` as their context, so neither the reason nor a caller sees `'$ws_read'/4`.

### Options

- `http_open_websocket/3`: `subprotocols(List)`, `max_message_size(Bytes)`, and any of `http_open/3`'s (`request_header/1` for an `Origin`, `timeout/1`, `cacert_file/1`, ...).
- `http_upgrade_to_websocket/3`: `guarded(Bool)` (default true), `subprotocols(List)`, `max_message_size(Bytes)`, `timeout(T)`.
- `ws_receive/3`: `format(string|json|prolog)`. With `prolog`, the other options go to `read_term/3`.
- `ws_open/3`: `mode(client|server)` (default client, as SWI), `max_message_size(Bytes|infinite)` (default 16 MB, as SWI), `subprotocol(P)`. `buffer_size(N)` is accepted and ignored, since every message goes out as one frame. `close_parent(false)` is a domain error, since WS is the stream itself.

### JSON

`format(json)` and `json(J)` use library(json)'s form (`json_chars//1`), for example `pairs([string("n")-number(1)])`. That is neither SWI's dicts nor its classic `json([n=1])`, so code that builds or matches JSON terms changes when ported. JSON text is the same on the wire either way.

## Where the work goes

**Prolog, `library/http/websocket.pl`:**
- both handshakes;
- the message API and its formats;
- ping replies;
- the close handshake and the guard around a server goal.

**C:** framing, masking, reassembly and validation, over the stream's own buffer. Framing in Prolog would cost a call per byte. `$bread/3` is no help here. It does read raw blocks, keeping the bytes intact (`$bwrite/2` writes them back exactly). But it returns a string, which Prolog reads as UTF-8 characters, not bytes, so a header byte such as `0x81` can't be looked at. Five builtins, in a new `src/bif_websocket.c`:

- **`'$ws_open'(+S, +Mode, +MaxSize, +Subprotocol)`** attaches WebSocket state to the stream: role, size limit, subprotocol, a partial-message buffer, and close sent/received flags.
- **`'$ws_read'(+S, -Opcode, -Code, -Data)`** returns the next control frame or complete data message.
  - Fragments are joined in the stream's message buffer; control frames may come between them and are returned at once.
  - Text is checked as UTF-8 once the message is whole, since a character may straddle fragments, and returned as a string. Binary, ping and pong data are returned as a string of chars 0..255, as SWI reads them. A close is Opcode `close`, Code its code (1005 when it had no payload) and Data its reason.
  - At end of file Opcode is `eof`. A protocol error is Opcode `error` and Data why, such as `mask` or `utf8`, which `ws_receive/3` throws with its own context. A message over the limit throws `resource_error(max_message_size)` from C. After either error the stream is out of step with the frames, so later reads give `eof`.
  - The read is resumable like `$bread/3`'s: the header and payload read so far are kept in the WebSocket state across a task's yields, EAGAIN waits and read timeouts, and a restart carries on from there.
  - A second reader gets `permission_error(input, busy_stream)`.
  - Both refuse a direction the stream's mode lacked when it became a WebSocket, with `permission_error(input, stream)` or `permission_error(output, stream)`, rather than call stdio on it: on Windows' msvcrt a write to a read-only `FILE` lands in its unread input.
  - Bytes already buffered when the handshake ends are used first, since a server may send a frame in the same packet as its 101.
- **`'$ws_write'(+S, +Opcode, +Code, +Data)`** sends one frame (FIN set), masked when the role is client. Code is a close's code, or 0 for a close with no payload. Any code but those a peer accepts (1000-1003, 1007-1014, 3000-4999) is `domain_error(websocket_close_code, Code)`, and `ws_send/2` refuses 0.
  - The key is 4 fresh bytes from the source `crypto_n_random_bytes/2` uses.
  - Header and payload are built in one buffer and written, then flushed.
  - On Windows a socket's frames go out by `send()` (`tpl_sock_send()`), not stdio, whose writes on a socket block whatever FIONBIO says. A task sending to a full socket would otherwise hold its thread, and a task receiving the echoes on that thread could never run: 20 MB echoed between two tasks hung there.
- **`'$ws_state'(+S, -Mode, -Subprotocol, -CloseSent, -CloseReceived)`**, for `ws_property/2` and `ws_close/3`. It fails for a stream that is not a WebSocket, or is closed.
- **`'$ws_linger'(+S, -Done)`**, for `ws_close/3` after a read error or end of file. The first call shuts a plain socket's sending side, so the peer reads end of file after our close (a TLS socket is left open, as a raw shutdown would cut off its close_notify). Each call reads and drops what comes, `Done` true at end of file. It takes the read turn, and a task parks in it as in `'$ws_read'/4`.

The state hangs off the stream (`str->ws`) and is reference-counted: `close/1` detaches it, under the I/O lock, and a call still in progress in another thread finds it closed at its next read or write rather than freed.

Trealla streams have no lock, and the WebSocket state adds a mutex (none in NOTHREADS builds) and a write turn:
- **The write turn**, a writer's for the whole frame, so threads and tasks sharing a WebSocket don't interleave frames. It is a field under the I/O lock, not a mutex, since a task may park holding it. Other writers wait: a thread in 1 ms naps, a task by yielding.
- **An I/O lock**, held only around each read or write call. A TLS session can't be used by two threads at once, even one reading and one writing, and the stream's error and EOF flags are shared too.

The I/O lock is not held while waiting for the socket. Sockets are non-blocking, so a reader waits for readability and a writer for room with no lock held, and then locks for the call. Otherwise a reader waiting for data would block every writer, and one side's full send buffer could deadlock both.

A task parks rather than wait, a reader for input and a writer for room, so its thread's other tasks run meanwhile; a writer's unsent bytes stay in the WebSocket state. A task cancelled while parked gives up its read or its write turn when it ends: the next reader goes on with the frame under way, and the next writer sends the rest of the unsent frame before its own, so the stream stays in step.

A data message larger than `max_message_size` is refused from the frame header, before anything is allocated.

## Errors and close codes

`'$ws_read'` refuses these, with the error terms SWI uses where it has one. A guarded server goal closes with the code shown, then the connection.

| Condition | Error | Close code |
|---|---|---|
| mask bit wrong for the role; a reserved bit set; unknown opcode | `syntax_error(websocket(Why))` | 1002 |
| control frame fragmented or over 125 bytes | `syntax_error(websocket(Why))` | 1002 |
| continuation with no message started, or a new message while one is unfinished | `syntax_error(websocket(Why))` | 1002 |
| 64-bit length with the top bit set; close payload of 1 byte; invalid close code | `syntax_error(websocket(Why))` | 1002 |
| text or close reason not valid UTF-8 | `syntax_error(encoding(utf8))` | 1007 |
| message over `max_message_size` | `resource_error(max_message_size)` | 1009 |
| the goal failed or raised anything else | | 1011 |

UTF-8 is checked strictly: no overlong forms, no surrogates, nothing past U+10FFFF. Trealla's own decoder is lenient, so this is a separate check. NUL is valid.

Close codes accepted from the peer: 1000-1003, 1007-1014 and 3000-4999. 1012-1014 are registered with IANA and sent by real servers; older Autobahn versions count them as invalid.
- End of file at a frame boundary is `[opcode(close), data(end_of_file)]`.
- Mid-frame it is `syntax_error(websocket(unexpected_eof))`, and no close is sent.

On receiving a close, `ws_receive` echoes it with the same code if no close has been sent yet (RFC 6455 5.5.1). It then returns the close message, and the caller closes the stream.

`ws_close/3`:
- sends `close(Code, Data)` unless one has gone already;
- then, unless a close has come already, reads until one does;
- data messages in between are dropped, since the RFC lets the peer keep sending until it sees our close. SWI raises `websocket_error(unexpected_message, Reply)` instead;
- if the read ends in an error, or meets end of file, it lingers, with `'$ws_linger'/2`, until the peer closes. A read error leaves the peer's bytes unread (the rest of a frame over the size limit, say), and closing a socket with unread input sends a reset, not a FIN. A Windows peer drops what it had not read yet when a reset comes, our close frame included: it read plain end of file, not 1009, until this was added. Neither SWI nor the RFC does this, but web servers do (nginx's lingering close);
- the wait, lingering included, is bounded by the `timeout/1` given, or 10 seconds, so a peer that never answers can't hold a thread;
- the stream is closed in every case.

A send to a peer that has gone raises an I/O error, and Trealla closes the stream. Probed on macOS: the next write gets `existence_error(stream, S)`, with no SIGPIPE. So `ws_close/3` and the server guard treat an already-closed stream as closed, not as an error. Linux needs the same probe, since a stray SIGPIPE there kills the process.

## Handshakes

**Client (`http_open_websocket/3`):**
- Sends `Upgrade: websocket`, `Connection: Upgrade`, `Sec-WebSocket-Version: 13` and `Sec-WebSocket-Key`, the base64 of 16 random bytes. SWI sends the fixed `___SWI-Prolog___`; the RFC wants a random key.
- Sends `Sec-WebSocket-Protocol` if `subprotocols/1` was given.
- Calls `http_open/3` with `status_code/1`, so a non-2xx reply isn't an error, and `header/2` for the accept and protocol fields.
- Requires status 101, the accept key matching, and a chosen subprotocol that was offered. Otherwise it closes and raises `permission_error(open, websocket, URL)`, as SWI.
- Needs two changes to `http_open/3` first:
  - It always sends `Connection: close`, which contradicts `Connection: Upgrade`. It should take SWI's `connection(Value)` option in place of that header, as `http_open_websocket/3` passes it.
  - Its `body_stream/5` closes the connection for any status under 200 and returns an empty string stream, so a 101 is lost. It should hand back the connection itself for a 101, with any bytes read past the headers still in its buffer.

**Server (`http_upgrade_to_websocket/3`):**
- Requires `GET`, an `Upgrade` token `websocket` and a `Connection` token `upgrade` (both ignoring case), `Sec-WebSocket-Version: 13`, and a key that decodes to 16 bytes.
- A wrong version gets 426 with `Sec-WebSocket-Version: 13` (RFC 6455 4.4). Anything else missing gets 400.
- Accept key: base64 of the SHA-1 of the key followed by `258EAFA5-E914-47DA-95CA-C5AB0DC85B11`. Base64 over raw bytes is a few lines of Prolog here, since `base64/3` encodes UTF-8 and runs once per connection.
- Subprotocol: the first the client offers that `subprotocols/1` lists, as SWI.
- The 101 goes out through `http_switch_protocol/2`.
- `http_handler/3` exists, so SWI's `http_handler(root(ws), http_upgrade_to_websocket(echo, []), [spawn([])])` ports as written. `spawn/1` is ignored, since the upgrade makes its own thread.
- `Origin` isn't checked, as in SWI. A browser-facing server should check `memberchk(origin(O), Request)` before upgrading. The docs should say so, since cross-site WebSocket hijacking needs only a page the user visits.

## Concurrency

Trealla's `http_server/2` serves one request at a time, and runs the goal `http_switch_protocol/2` hands over inside that loop. Run inline, a guarded WebSocket goal would hold the whole server for the life of the connection. So `http_upgrade_to_websocket/3`:
- with threads: runs the guarded goal in a detached thread, which owns and closes the connection;
- without threads (WASM, Cosmopolitan): runs it inline, one connection at a time, and the docs say so.

A task per connection would serve NOTHREADS builds better, if the accept loop can run as a task too. That is left for later.

Reads: one reader per WebSocket. A second gets `permission_error(input, busy_stream)`, as with `$bread/3`. Writes: any number of threads and tasks, one frame at a time.

## Differences from SWI, in one place

- `ws_receive` returns an option list, not a dict, and `ws_send/2` takes that list.
- `ws_open/3` returns the stream itself rather than a filter stream, and the WebSocket isn't a stream pair.
  - SWI's idiom of `ws_open` on the input and the output, then `stream_pair/3`, becomes one `ws_open` (Trealla has no `stream_pair/3`).
  - `ws_start_message/3`, `ws_send/1` and writing to the WebSocket with stream predicates aren't provided.
- Every message is one frame, so `buffer_size/1` does nothing.
- JSON terms are library(json)'s, not SWI's dicts or classic `json/1` terms.
- Stricter than SWI: random client keys, reserved bits refused, control payloads limited, close codes checked on send, and data skipped while `ws_close/3` waits, with a time limit.

## Tests

- **Frames:** the RFC 6455 5.7 byte sequences, written to and read from a file with `$ws_write`/`$ws_read`:
  - "Hello" unmasked, then masked with key `37 fa 21 3d`;
  - "Hel" + "lo" in fragments;
  - a ping with payload;
  - 256-byte and 64 KB binary, for the 16- and 64-bit lengths.
  - Plus every row of the error table, as hand-made bad frames.
- **Round trip** (tests/misc, threads only, with the same output from NOTHREADS builds): `http_server/2` with an upgrade handler, and a client in the same process sending:
  - text, binary, JSON and Prolog messages, a ping, a fragmented message from a raw socket, a message over the limit;
  - then the close handshake from each side.
- **Concurrency** (threads only): one thread receiving while others send, over `ws://` and `wss://`, to exercise the I/O lock and the write turn.
- **Tasks**: one task sending 20 MB while another receives the echoes, and a reader and a writer cancelled while parked, after which the next reader and writer carry on and the echoes stay whole.
- **Over TLS** (tests/misc/websocket_wss.pl, the same output from builds without TLS or threads): the messages, closes, size limit and task checks again over `wss://`, plus a 70,000-character text of two-byte characters and a 1 MB binary, which cross many TLS records. The size limit's close comes after a lingering read with no shutdown on TLS.
- **Windows**: CI runs `make test`, not `make misc`, so these round trips ran on Windows only in a VM: a cross-built x64 binary without TLS, and CI's x64 and ARM64 release builds with it. The VM's `Sleep(1)` takes about 167 ms, so the 20 MB task check over `wss://` there sometimes runs past its 20 s limit; everything else passed.
- **Interop**, by hand, not in CI: against SWI's server and client, and `websocat` if Homebrew has it. The Autobahn test suite is the full conformance check, but it needs Docker or Python 2, which this Mac doesn't have, so CI or another machine.
  - Done against SWI 11.1 both ways: subprotocol, text, binary, ping, JSON and Prolog messages, a 70,000-byte text, and the close. `websocat` is not installed here (Homebrew has 1.14.2); Autobahn not run.

## Size

About 450 lines of C (framing, strict UTF-8, the two locks), 350 of Prolog, and the two `http_open/3` changes. As built: about 730 lines of C without comments and blank lines, 490 of Prolog with its documentation.

## Open questions

- A task per connection for NOTHREADS server builds (see Concurrency).
- Streaming a large message out in fragments (SWI's `buffer_size/1`), only if someone needs it.
- `ws_open/3` on separate input and output streams, such as a pipe pair. As designed it takes one bidirectional stream. A two-stream WebSocket could be a `'$ws'(In, Out)` term if a use turns up.
