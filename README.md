Trealla Prolog
==============

For programming logic. An ISO Prolog interpreter in C.

- MIT licensed
- Runs on Linux, Android, MacOS, \*BSD, Windows, FreeRTOS, RISC/OS, Haiku, OpenIndiana, Solaris & Tribblix
- Runs on many boards eg. RISC-V, ESP-32 (using FreeRTOS) and bare-metal RPi4
- Integers & Rationals are unbounded
- Atoms and strings are UTF-8 of unlimited length
- The default double-quoted representation is *chars* list
- Strings & slices are efficient (especially with mmap'd files)
- Effectively unlimited arity for compounds
- Rational trees
- Garbage collection
- REPL with history
- Builds for Cosmopolitan, WebAssembly (WASI) & Go
- Cosmopolitan builds can also boot with no host OS (bare-metal)
- API for calling from C (or by using WASM from Go & JS)
- Foreign function interface (FFI) for calling out to user code
- Access SQLITE databases using builtin module (uses FFI)
- FFIs for Raylib & Raymath, GNU Scientific Library (GSL)
- FFIs for PLplot, Graphviz, GLPK, utf8proc, PCRE2, igraph & cairo
- FFIs for Sqlite3 & Postgres & zmq
- Bi-directional Python interface (Janus)
- Concurrency via threads / tasks / futures / engines (aka. generators) & actors
- Erlang-style nodes: actors across processes and machines over WebSockets
- Definite Clause Grammar (DCGs)
- Attributed variables with freeze/2, dif/2 & when/2
- Constraints: CLP(B) & CLP(Z)
- Delimited continuations
- Blackboarding primitives
- Tabling
- Socket(s) library

Available from: [https://github.com/trealla-prolog/trealla](https://github.com/trealla-prolog/trealla).

Website, with the docs and a playground that runs Trealla in the browser:
[https://trealla-prolog.github.io/trealla-prolog/](https://trealla-prolog.github.io/trealla-prolog/).

Runs with [Jupyter Notebooks](https://github.com/LogtalkDotOrg/logtalk-jupyter-kernel#readme).

Development now is driven largely by supervised Claude Code sessions.


Logo
====

<img src="site/src/assets/trealla-mark.svg" alt="The Trealla mark: the letters t, p and l on stacked glass panes, their colours adding where they overlap" width="160">


Usage
=====

	tpl [options] [files] [-- args]

where options can be:

| Option | Meaning |
|---|---|
| `-O0`, `--noopt` | no optimization |
| `-f` | *.tplrc* not loaded |
| `-l file` | load file |
| `file` | load file |
| `-g goal` | query goal (may be repeated; one that fails exits 1, one that throws exits 2) |
| `--library path` | alt to TPL_LIBRARY_PATH env var |
| `-t`, `--trace` | trace |
| `-q`, `--quiet` | quiet mode (no banner) |
| `-v`, `--version` | version |
| `-h`, `--help` | help |
| `-d`, `--daemon` | daemonize |
| `-w`, `--watchdog` | create watchdog |
| `--autofail` | autofail queries at the toplevel |
| `--consult` | consult from STDIN |
| `--nolimit` | no memory limit |
| `--nogc` | no garbage collection in the global heap, as `set_prolog_flag(gc, false)` |
| `--index-check` | verify indexed lookups against a linear scan (debug, slow) |

For example:

	tpl -g test2,halt samples/sieve

Invocation without any goal presents the REPL.

The default path to the library is relative to the executable location.

The file *~/.tplrc* is consulted on startup unless the *-f* option is present.

When consulting, reconsulting and deconsulting files the *.pl* version
of the filename is always preferred (if not specified) when looking for a
file.


Installing
==========

On macOS and Linux, Trealla is in Homebrew core:

	brew install trealla-prolog

That puts `tpl` on the path, the library under `share/trealla`, and
`trealla.1` in the man pages. The C embedding API comes with it, as
`libtrealla.a` and `trealla.h`, so `samples/embed.c` builds against it
directly.

Bottles are prebuilt for Apple Silicon and for Linux on both
architectures, so those need no compiler. An Intel Mac has no bottle and
builds from source, which wants the packages below.

Build it from source instead if you want a configuration the bottle does
not carry - no FFI, no SSL, ISOCLINE in place of EDITLINE - or if you are
targeting anything freestanding.

### GNU Guix

Install Trealla with GNU Guix:

	guix install trealla-prolog


Building
========

Written in plain-old C99.

	git clone https://github.com/trealla-prolog/trealla.git
	cd trealla

On Debian-like systems, you will need to install (if not already) the following
packages to set up a build environment:

	sudo apt install build-essential git libedit-dev libffi-dev libssl-dev

Then...

	make

To build without FFI:

	make NOFFI=1

To build without SSL:

	make NOSSL=1

TLS (sockets opened with `ssl(true)` and the crypto predicates over
it, such as `crypto_data_hash/3`) comes from OpenSSL. LibreSSL works in its place,
from Homebrew's keg or installed as the system's OpenSSL. mbed TLS
(4.x, or 3.6 LTS) is a second backend, Apache-2.0 like OpenSSL.
wolfSSL's OpenSSL layer works too, but wolfSSL is GPLv3 unless
licensed otherwise, so build with it only for your own use:

	make OPENSSL=libressl     # Homebrew's LibreSSL keg
	make MBEDTLS=1            # needs libmbedtls-dev, or brew install mbedtls
	make WOLFSSL=1            # needs wolfSSL built with --enable-opensslextra

mbed TLS has no CA store of its own, so with `verify(true)` and no
`cacert/1` it reads what `SSL_CERT_FILE` or `SSL_CERT_DIR` name, else the
first of the usual bundles (`/etc/ssl/certs/ca-certificates.crt` and
the like, Homebrew's first on macOS). On Windows, mbed TLS, LibreSSL, wolfSSL
and OpenSSL before 3.2 are handed the roots in Windows' own store.

To build without pre-emptive multi-threading support:

	make NOTHREADS=1

To build (as a last resort) with the included ISOCLINE sources (most native builds default
to EDITLINE; WASI uses its own simple line reader).

	make ISOCLINE=1

Older compilers may require:

	make NOPEDANTIC=1

to avoid issues with newer flags.

Finally...

	make install

to install locally.

Optionally...

	make test

and there should be no errors.

The tests want a UTF-8 locale, and `make test` picks one rather than leaving
it to chance: a UTF-8 locale you have already set is kept, and otherwise
`C.UTF-8` or `en_US.UTF-8` is used if the system has either. So there is
normally nothing to do. On a system with no UTF-8 locale at all it says so and
runs under C, where a handful of tests on accented text differ - `writeq`
quotes a non-ASCII atom only when the C library calls its characters
alphabetic, and that is the locale's decision, not Trealla's. The choice is
made in `tests/locale.sh`, which the CI workflow sources too.

Further, to check for memory errors (out-of-bounds, use-after-free,
null-pointer):

	make clean && make sanitize && make test

Should ideally show none (there may a few spurious errors). Note this
does not check for leaks on macOS - AddressSanitizer's LeakSanitizer
is Linux-only.

To check for leaks, on either platform:

	make clean && make leakcheck && make leaks

`make leaks` picks the right tool for the platform it's run on:
`valgrind` on Linux, macOS's own `leaks` command elsewhere (valgrind
has no current Apple Silicon support). Either way it needs the
`leakcheck` build, not `debug` or `sanitize` - neither tool can inspect
a sanitizer-instrumented binary.


On macOS:

	brew install libffi openssl coreutils


Building with Cosmopolitan
==========================

Cosmopolitan uses the included ISOCLINE.

	make cosmo

That build has no TLS. For TLS, build mbed TLS 3.6 with cosmocc and name
its source tree, as the release binary does:

	make -C mbedtls-3.6.8/library static CC=cosmocc AR=cosmoar
	make cosmo MBEDTLS_DIR=$PWD/mbedtls-3.6.8

It finds CA roots as any mbed TLS build does, Homebrew's bundle included.
On Windows there are none to find, so give `cacert/1` or set
`SSL_CERT_FILE` there.

Cosmopolitan can also boot bare-metal or Qemu via boot-sector.


Freestanding and bare-metal ports
=================================

Trealla also has a freestanding profile, a QEMU RV32 reference firmware and a
generic board adapter template. See the
[freestanding porting guide](docs/freestanding-porting.md) for the service
contract, build shape and validation checklist.

	make freestanding
	make port-template-smoke
	make qemu-riscv32-smoke

Raspberry Pi 4
--------------

The [Pi 4 adapter](ports/rpi4/README.md) boots the BCM2711 bare metal, with no
operating system: it parks the spare cores, drops to EL1, brings up the MMU and
caches, drives PL011 UART0 as the console, and sleeps the core between looks on
the generic timer's event stream rather than spinning. It needs the Arm GNU
bare-metal toolchain for `aarch64-none-elf`.

It is a proof of concept rather than something to build a product on: no
interrupts, one core with the other three parked, no filesystem, no memory
protection, a static-address network stack with no authentication anywhere,
an Ethernet driver for hardware with no public datasheet, and every driver
here exercised on a single board.

	make rpi4                 # ports/rpi4/kernel8.img, for the boot partition
	make rpi4-smoke           # build and boot it under QEMU
	make rpi4-screen          # boot it and read the console back out of the pixels

An image can boot straight into a program of your own, which is the bare-metal
counterpart of `make compile main=...`:

	make rpi4-app main=ports/rpi4/hello.pl

The board is reached from Prolog: GPIO (see the [GPIO notes](docs/gpio.md)), an
HDMI console and drawing over the VideoCore framebuffer (`fb_size/2`,
`fb_clear/1`, `fb_pixel/3`, `fb_rect/5` and `fb_text/4`), and Gigabit Ethernet -
opt-in, because QEMU has no GENET to emulate and CI boots what it builds:

	make rpi4-app main=ports/rpi4/readings.pl RPI4_NET=1

A network image carries an IPv4/ARP/ICMP/UDP stack, the UDP subset of
`library(socket)` and `library(tftp)` itself, so a board answers ping, serves
readings over TFTP as though they were files, and can fetch files in turn. See
the [freestanding networking notes](docs/freestanding-networking.md).

All of this has run on a physical Pi 4 as well as under QEMU, which matters
because the interesting failures are the ones emulation cannot show: cache
maintenance against a GPU that reads RAM directly, an Ethernet port whose reset
values route every frame nowhere, and a core that really does stop between
looks. The port's own README lists what hardware proved. A Raspberry Pi 5 port
is researched but not started - see the [Pi 5 notes](docs/freestanding-rpi5.md).

Arduino Nano ESP32
------------------

The `freestanding` profile also includes an ESP-IDF adapter for the Arduino
Nano ESP32. It targets the board's ESP32-S3, places Trealla's static BSS and
owned heap in the 8 MB PSRAM, embeds a Prolog smoke program in flash and uses
the native USB Serial/JTAG console.

	source ~/.espressif/tools/activate_idf_v6.0.2.sh
	make arduino-nano-esp32
	cd ports/arduino-nano-esp32
	idf.py -p /dev/cu.<board-port> flash monitor

The run is successful when the serial console ends with
`TREALLA NANO ESP32 COMPLETE`. See the
[Nano ESP32 port notes](ports/arduino-nano-esp32/README.md) for memory figures,
configuration details and the full validation procedure.


Building with MUSL
==================

On Ubuntu:

	sudo apt install musl-tools
	make CC=musl-gcc OPT=-static NOFFI=1 NOSSL=1 ISOCLINE=1


WebAssembly (WASI)
==================

Trealla has support for WebAssembly System Interface (WASI).

For an easy build envrionment, set up
[wasi-sdk](https://github.com/WebAssembly/wasi-sdk).
[Binaryen](https://github.com/WebAssembly/binaryen) is needed for optimization.

To build the WebAssembinary binary, set CC to wasi-sdk's clang:

	make CC=/opt/wasi-sdk/bin/clang wasm

Setting WASI_CC also works as an alternative to CC.


Cross-compile for Windows x64
=============================

To cross-compile on Linux and produce a Windows/x86-64 executable...

	sudo apt install mingw-w64
	make WIN=1 NOFFI=1 NOSSL=1

```console
	$ file tpl.exe
	tpl.exe: PE32+ executable (console) x86-64, for MS Windows
```

Some have reported success with a native Windows build using msys2.


Cross-compile for Linux x86
===========================

To cross-compile on Linux and produce a Linux/x86-32 executable...

	sudo apt install gcc-multilib
	sudo apt install libssl-dev:i386 libffi-dev:i386 libedit-dev:i386
	make OPT=-m32

```console
	$ file tpl
	tpl: ELF 32-bit LSB shared object, Intel 80386, version 1 (SYSV), dynamically linked, interpreter /lib/ld-linux.so.2, BuildID[sha1]=31f643d7a4cfacb0a34e81b7c12c78410493de60, for GNU/Linux 3.2.0, with debug_info, not stripped
```


Licences
========

Trealla itself is MIT licensed (see `LICENSE`), and a standard build
links nothing under the GPL:

- libedit (BSD) for the line editor, libffi (MIT) for the FFI, and
  OpenSSL 3 (Apache-2.0) for TLS and hashing, or LibreSSL or mbed TLS
  in its place (see Building).
- The Windows release adds the DLLs it ships with: dlfcn-win32 (MIT),
  libwinpthread (MIT and BSD), wineditline (BSD) and OpenSSL.
- Vendored sources: imath (MIT), isocline (MIT), sre (public domain),
  and parts of musl (MIT) in `src/bif_streams.c`.
- Library code derived from SWI-Prolog is BSD-2 (see `ATTRIBUTION`),
  and CLP(Z) is MIT.

The GPL comes in only if you ask for it:

- `make READLINE=1` links GNU readline (GPLv3) in place of libedit.
- `make WOLFSSL=1` links wolfSSL (GPLv3, or a commercial licence).
- The FFI bindings `library(gsl)` and `library(glpk)` load GPLv3
  libraries, and `library(igraph)` a GPLv2+ one. They are loaded at
  run time, only by a program that uses those modules, and nothing is
  linked at build time.

So a program that uses none of these has no GPL code in its process.
One that does, and is distributed, should be checked against the terms
of the library it loads.


Contributions
=============

Contributions are welcome.


Acknowledgements
================

This project (in current incarnation) started in March 2020 and it
would not be where it is today without help from these people:

- [Xin Wang](https://github.com/dram)
- [Paulo Moura](https://github.com/pmoura)
- [Markus Triska](https://github.com/triska)
- [Jos De Roo](https://github.com/josd)
- [Ulrich Neumerkel](https://github.com/uwn)
- [Guregu](https://github.com/guregu)


Unbounded integers (Bigints) and Rationals
==========================================

For unbounded arithmetic Trealla uses a modified fork of the
[imath](https://github.com/infradig/imath)
library, which is partially included in the source. Note, unbounded
integers (aka. bigints) are for arithmetic purposes only and will give a
type_error when used in places not expected. The *imath* library has a bug
whereby printing large numbers becomes exponentially slower (100K+ digits).

Rationals are read and written in SWI-Prolog's *1r3* syntax, which reads
back as the same number. In strict ISO mode *1r3* is a syntax error and a
rational is written as *1 rdiv 3*.


Floats
======

Floats are written with the fewest digits that read back as the same
double, and with a bare exponent: *1.0e15*, *1.0e-5*. Setting
*set_prolog_flag(float_representation_concise,false)* gives the C-style
exponent that SWI writes instead: *1.0e+15*, *1.0e-05*. The flag is
global and doesn't affect the *~e* and *~g* format directives.


Strings
=======

Double-quoted strings, when *set_prolog_flag(double_quotes,chars)* is set
(which is the default) are stored as packed UTF-8 byte arrays. This is
compact and efficient. Such strings emulate a list representation and
from the programmer point of view are very much indistinguishable from
lists. As "abc" and [a,b,c] are the same term, there is no *string/1*
type test.

A good use of such strings is *open(filename,read,Str,[mmap(Ls))*
which gives a memory-mapped view of a file as a string *Ls*. List
operations on files are now essentially zero-overhead! DCG applications
will gain greatly (*phrase_from_file/[2-3]* uses this).

Both strings and atoms make use of low-overhead reflist-counted byte slices
where appropriate.


Tabling
=======

A predicate declared *:- table p/2* is memoized: each distinct call
variant is computed once, its answers stored, and later calls read them
back. That makes left-recursive definitions terminate where ordinary
SLD resolution loops forever, and collapses exponential recomputation
into lookup. Tables are keyed by *variant* — *p(X,Y)* and *p(A,B)*
share one, *p(X,X)* does not — and are private to the thread that built
them unless declared otherwise.

```console
	:- use_module(library(tabling)).
	:- table path/2.

	path(X,Y) :- path(X,Z), edge(Z,Y).		% left-recursive
	path(X,Y) :- edge(X,Y).

	edge(a,b). edge(b,c). edge(c,a).

	?- findall(Y, path(a,Y), Ys).
	Ys = [b,c,a]
```

Such a table is frozen once complete: it will not notice later changes
to *edge/2*, and each thread or engine builds its own. Declaring it *incremental*
lifts the first restriction. Both halves opt in — the table, and each
dynamic predicate it consults — after which an assert or retract
invalidates the table and the next call recomputes it, rather than
quietly serving stale answers.

```console
	:- use_module(library(tabling)).
	:- dynamic(edge/2).
	:- incremental(edge/2).
	:- table path/2 as incremental.

	path(X,Y) :- path(X,Z), edge(Z,Y).
	path(X,Y) :- edge(X,Y).

	edge(a,b). edge(b,c).

	?- findall(Y, path(a,Y), Ys).
	Ys = [b,c]
	?- assertz(edge(c,d)), findall(Y, path(a,Y), Ys).
	Ys = [b,c,d]
```

SWI's *:- dynamic edge/2 as incremental* and
*:- dynamic([edge/2], [incremental(true)])* declare it too. A tabled
predicate may itself be dynamic, declared before or after its table:
assert and retract then change its clauses, and if both its table and
the predicate are incremental the next call recomputes the table.

Changing such a predicate from inside an incremental table that has
already called it, while the table is still being computed, raises
*permission_error(update, variant, Goal)*, as in SWI, and leaves the
predicate unchanged: the table would otherwise complete on the old
clauses.

Two other declarations are available. A *mode-directed* spec such as
*:- table cost(_,_,min)* aggregates at insert instead of storing every
answer: the argument written as *min* or *max* is combined rather than
distinguished, so the table keeps one best answer per key made from the
remaining arguments — turning "all paths" into "shortest path" with no
separate minimisation pass. The modes are SWI's: *first* (or *-*),
*last*, *min*, *max*, *sum*, *lattice(PI)*, where *PI(Old, New, Joined)*
joins two answers, and *po(PI)*, which keeps the old answer when
*PI(Old, New)* holds. Key arguments are written *_*, *index* or *+*, and
several arguments may be moded, each joined on its own. A moded
argument must be unbound when called. And *:- table p/1 as shared* publishes a
table once complete so other threads reuse it instead of each building
their own. Shared and incremental are mutually exclusive: invalidation
rewrites a table, which is exactly what publication promises never
happens.

A table is of the module that defines the predicate, as in SWI, so two
modules can each table a predicate of one name. A module file may table
its own, and *:- table m:p/1* does so for *m*, also after its clauses
have been loaded. What takes a goal or a name, as *tnot/1*,
*current_table/2* and *abolish_table/1* do, looks in the module it is
called from, or in *M* for *M:Goal*. Loading a file again, or
*destroy_module/1*, drops the tables there are, as they may be of
clauses that have gone.

Tables are listed with *current_table/2* and dropped with
*abolish_table/1* for one predicate, *abolish_table_subgoals/1* for the
calls that unify with a goal, or *abolish_all_tables/0* for all. As in
SWI, *library(tables)* has XSB's predicates for the rest:
*get_calls/3* and *get_call/3* find tables, *get_returns/2* (and its
*_and_tvs/3* and *_and_dls/3* forms) reads their answers, *get_residual/2*
the delay lists of undefined ones, and *abolish_table_call/1,2*,
*abolish_table_pred/1* and *abolish_module_tables/1* drop them. *set_prolog_flag(tabling,false)* runs
tabled predicates as plain calls, making an A/B comparison a one-liner.
The flags *max_table_answer_size*, *max_table_subgoal_size* and
*max_answers_for_subgoal* (all *infinite* by default) bound a runaway
table with a *resource_error* instead of letting it exhaust memory.

A ground call is complete once it has an answer that holds outright, as
in SWI and XSB: the rest of its clauses are not run, so a tabled
*reach(a,z)* stops at its first proof, and a ground goal whose later
clauses would never end still answers.

An error raised inside a tabled predicate goes to its caller, as in SWI
and XSB. The tables it interrupts are emptied, so the next call starts
them again; those already complete are kept.

Negation of a tabled goal is *tnot/1*, as in SWI and XSB, with the
well-founded semantics: it completes the goal's table when it can, then
fails on an answer and succeeds on none (existentially, for a goal that
is not ground). A loop through the negation is delayed rather than
refused, and what the loop leaves open is *undefined*: such an answer
succeeds, but *call_delays/2* gives the literals it is conditional on,
*true* for an answer that holds outright. *undefined/0* is the atom that
is always undefined.

```console
	:- use_module(library(tabling)).
	:- table win/1.

	win(X) :- move(X,Y), tnot(win(Y)).

	move(a,b). move(b,a). move(b,c). move(c,d). move(a,c).

	?- findall(X-D, call_delays(win(X), D), Ws).
	Ws = [a-win(a),b-win(b),c-true]
```

Here *c* wins, *d* loses, and *a* and *b*, which can only move to each
other or to a winner, are undefined. An answer held up only by a
positive loop is false, as the well-founded semantics has it. At the
toplevel an undefined answer comes, as in SWI, after the residual
program it depends on, and shows its delays where *true* would go:

```console
	?- win(a).
	% WFS residual program
	    win(a) :-
	        tnot(win(b)).
	    win(b) :-
	        tnot(win(a)).
	   win(a).
```

With the flag *toplevel_list_wfs_residual_program* set to *false* it
says just *undefined*. *delays_residual_program/2*,
*call_residual_program/2* and *answer_residual/2* give the residual
program, or an answer's delays, as terms. A delay names an answer as
stored, so where SWI's residual shows an argument bound after the call,
Trealla's leaves it unbound. A tabled call or *tnot/1* inside
*findall/3*, *bagof/3*, *setof/3* or *with_output_to/2* that has to wait
on a table outside it raises *existence_error(reset, _)*, as in SWI: a
continuation can't take the collected solutions, or the captured
output, with it. A mode-directed table refuses a
conditional answer with a *permission_error*: *min* or *max* over an
answer that may not hold has no meaning.

Plain `\+` is left as it is, also as in SWI: sound when negation is
stratified, but through a loop with `p :- \+ q.` and `q :- \+ p.` both
tabled, *p* and *q* both succeed.

Non-standard predicates
=======================

	help/0
	help/1						# help(+functor) or help(+PI)
	help/2						# help(+PI,+atom) where *atom* can be *trealla*, *swi* or *tau*

	module_help/1				# help(+module)
	module_help/2				# help(+module,+functor) or help(+module,+PI)
	module_help/3				# help(+module,+PI,+atom) where *atom* can bw *trrealla*, *swi* or *tau*

	source_info/2				# source_info(+PI, -list)
	module_info/2				# module_info(+atom, -list)

	module/1					# module(?atom)
	modules/1					# modules(-list)
	compound_name_arity/3		# compound_name_arity(?compound,?atomic,?integer)
	compound_name_arguments/3	# compound_name_arguments(?compound,?atomic,?list)
	=@=/2						# A =@= B, true if A and B are variants
	\=@=/2						# A \=@= B
	expand_goal/2				# expand_goal(+callable,-callable)
	format_types/2				# format_types(+format,-list), library(prolog_format)
	format_spec/2				# format_spec(+format,-list), library(prolog_format)

*library(sandbox)* is *SWI-Prolog*'s, to check a goal before running
code from someone not trusted:

	safe_goal/1					# safe_goal(:callable)
	safe_call/1					# safe_call(:callable)
	safe_call/[2-8]				# safe_call(:callable,?term...)
	safe_guard/2				# safe_guard(:callable,-callable)
	safe_load/[2,3]				# safe_load(+atom,+source[,+opts])

*safe_goal/1* walks the goal, the clauses of the user and library
predicates it reaches, and the goals given to meta-predicates, and throws
*permission_error(call, sandboxed, G)* at the first predicate that is not
whitelisted, or an instantiation error where it can't tell what is called.
An application declares more, as in *SWI-Prolog*, with clauses for the
multifile *sandbox:safe_primitive/1*, *sandbox:safe_meta/2*,
*sandbox:safe_meta_predicate/1* and *sandbox:safe_global_variable/1*. A
bare goal there names the system predicate, as system predicates can't be
redefined, and a qualified one the library's, as in *lists:member(_,_)*.

Unlike *SWI-Prolog*'s, *safe_call/1* doesn't refuse a goal position that is
still a variable, as in *(member(G, Gs), call(G))*: *safe_guard/2* first
puts each one through *sandbox:safe_call/N*, which checks the goal when it
is called, a closure with its arguments added. *safe_goal/1* still throws
an instantiation error for one.

*safe_load/2* loads untrusted source into a module, as *SWI-Prolog*'s
*load_files/2* does with *sandboxed(true)*: the source is *string(Text)*,
*stream(S)* or *terms(List)*. A clause must be for that module and not a
system predicate or an expansion hook (*term_expansion/2*,
*goal_expansion/2*), and has its body guarded. A directive may declare the
module's own predicates dynamic, discontiguous, multifile, public,
meta_predicate or thread_local, but not tabled, declare an operator, which
stays the module's own, set a flag *sandbox:safe_prolog_flag/2* allows,
load a library by a relative path, or be a goal *safe_call/1* runs;
*sandbox:safe_directive/1* allows more. Grammar rules are translated, but
no *term_expansion/2* hook runs on the source. *initialization/1* goals
run once the rest is loaded, and then each clause body must pass
*safe_goal/1* unless the options have *check(false)*. A refusal throws,
leaving what was loaded so far, so load into a module of its own, as with
*in_temporary_module/3*.

As in *SWI-Prolog*, *predicate_property/2* also answers *defined*,
*interpreted*, *number_of_clauses(N)* and *number_of_rules(N)*, and for
tabling *tabled*, *tabled(Mode)* and *incremental*.

	in_temporary_module/3		# in_temporary_module(?atom,:callable,:callable)
	destroy_module/1			# destroy_module(+atom)

As in *SWI-Prolog*, *in_temporary_module/3* runs its setup goal then its
goal in a fresh module (named if the first argument is unbound) and
destroys it after, as *destroy_module/1* does. A module named for it must
not exist yet, or be empty, and a module loaded from a file can't be
destroyed. A goal still holding one of its predicates afterwards gets an
existence error, and so does code that was running in it, if it goes on
to assert, declare, import or load something there.

	load_text/2					# load_text(+atom,+opts)

	listing/0
	listing/1					# listing(+PI)

	abolish/2					# abolish(+pi,+list) as SICStus, or abolish(+atom,+integer) as SWI
	pretty/1					# pretty-print version of listing/1
	between/3
	msort/2						# version of sort/3 with duplicates
	samsort/2                   # same as msort/2
	merge/3
	format/[1-3]
	portray_clause/[1-2]
	predicate_property/2
	evaluable_property/2
	numbervars/[1,3-4]
	e/0
	name/2						# name(?atomic,?list), for SWI-Prolog compatibility
	tab/[1,2]

	get_unbuffered_code/1		# read a single unbuffered code
	get_unbuffered_char/1		# read a single unbuffered character

	read_from_atom/2            # read_from_atom(+atom,?term)
	read_from_chars/2	        # read_from_chars(+chars,?term)
	read_term_from_atom/3       # read_term_from_atom(+atom,?term,+optlist)
	atom_to_term/3				# atom_to_term(+atomic,-term,-bindings)
	read_term_from_chars/3	    # read_term_from_chars(+chars,?term,+optlist)

	read_from_chars_/3	        # read_from_chars+(?term,+chars,-rest)
	read_term_from_chars_/4	    # read_term_from_chars+(?term,+optlist,+chars,-rest)

	write_term_to_atom/3        # write_term_to_atom(?atom,?term,+oplist)
	write_canonical_to_atom/3   # write_canonical_to_atom(?atom,?term,+oplist)
	term_to_atom/2              # term_to_atom(?atom,?term)

	setrand/1                   # set_seed(+integer) set random number seed
	srandom/1                   # set_seed(+integer) set random number seed
	set_seed/1                  # set_seed(+integer) set random number seed
	get_seed/1                  # get_seed(-integer) get random number seed
	rand/1                      # rand(-integer) integer [0,RAND_MAX]
	random/1                    # random(-float) float [0.0,<1.0]
	random_between/3            # random_between(+int,+int,-int) integer [arg1,arg2]

	random_float/0              # function returning float [0.0,<1.0]
	random_integer/0            # function returning integer [0,RAND_MAX]
	rand/0                      # function returning integer [0,RAND_MAX]

	gensym/2					# gensym(+atom,-atom)
	reset_gensym/1				# reset_gensym(+atom)

	call_residue_vars/2			# call_residue_vars(+goal,-list)
	expand_term/2               # expand_term(+rule,-term)
	sub_string/5				# sub_string(+string,?before,?len,?after,?substring)
	atomic_concat/3             # atomic_concat(+atom,+list,-list)
	atomic_list_concat/2	    # atomic_list_concat(L,Atom)
	atomic_list_concat/3	    # atomic_list_concat(L,Sep,Atom)
	write_term_to_chars/3	    # write_term_to_chars(?chars,?term,+list)
	write_canonical_to_chars/3  # write_canonical_to_chars(?chars,?term,+list)
	chars_base64/3              # currently options are ignored
	chars_urlenc/3              # currently options are ignored
	hex_chars/2                 # as number_chars, but in hex
	octal_chars/2               # as number_chars, but in octal
	if/3, (*->)/2               # soft-cut
	call_det/2					# call_det(+call,?boolean)
	copy_term_nat/2             # doesn't copy attrs (same as copy_term/2)
	copy_term_with_attributes/2 # does copy attrs (opposite to copy_term/2)
	unifiable/3                 # unifiable(+term1,+term2,-Goals)
	?=/2                        # ?=(+term1,+term2)
	term_expansion/2
	goal_expansion/2
	cyclic_term/1
	term_singletons/2
	findall/4
	sort/4
	ignore/1
	is_list/1
	is_partial_list/1
	is_list_or_partial_list/1
	is_stream/1
	term_hash/2
	term_hash/3					# ignores arg2 (options)
	time/1
	inf/0
	nan/0
	\uXXXX and \UXXXXXXXX 		# Unicode escapes (for JSON)
	gcd/2
	powm/3						# evaluable, *SWI-Prolog* compatible
	uuid/1                      # uuid(-string)
	load_files/[1,2]
	ensure_loaded/1
	module/1
	line_count/2
	atom_number/2				# *SWI-Prolog* compatible
	cfor/3						# cfor(+evaluable,+evaluable,-var)
	repeat/1					# repeat(+integer)
	make/0
	argv/1						# argv(-list)
	raw_argv/1					# raw_argv(-list)

	rdiv/2						# evaluable
	numerator/1					# evaluable
	denominator/1				# evaluable
	rational/1
	rational/3					# rational(+term,-integer,-integer)

	with_output_to(chars(Cs), Goal)		# *SWI-Prolog* compatible
	with_output_to(string(Cs), Goal)	# *SWI-Prolog* compatible
	with_output_to(codes(Cs), Goal)		# *SWI-Prolog* compatible
	with_output_to(atom(Atom), Goal)	# *SWI-Prolog* compatible
	with_output_to(chars(Cs, Tail), Goal)	# *SWI-Prolog* compatible
	with_output_to(codes(Cs, Tail), Goal)	# *SWI-Prolog* compatible
	open_string(+Text, -Stream)		# *SWI-Prolog* compatible

format/3 takes the same sinks as with_output_to/2: atom(A), string(S), chars(Cs), codes(Cs), and
the difference lists chars(Cs, Tail) and codes(Cs, Tail). A bound argument is compared, as in SWI.

	divmod/4                    # *SWI-Prolog* compatible
	read_line_to_codes/2	   	# *SWI-Prolog* compatible
	read_line_to_string/2		# *SWI-Prolog* compatible
	read_file_to_string/3		# *SWI-Prolog* compatible
	read_string/3				# *SWI-Prolog* compatible
	read_string/5				# *SWI-Prolog* compatible
	split_string/4				# *SWI-Prolog* compatible
	option/2-3					# *SWI-Prolog* compatible (see library(option))
	findnsols/4					# *SWI-Prolog* compatible (an integer count, not count(N))
	writeln/1					# *SWI-Prolog* compatible
	writeln/2					# *SWI-Prolog* compatible
	call_nth/2					# *SWI-Prolog* compatible
	offset/2					# *SWI-Prolog* compatible
	limit/2						# *SWI-Prolog* compatible
	call_with_time_limit/2		# *SWI-Prolog* compatible
	call_with_inference_limit/3	# *SWI-Prolog* compatible
	time_out/3					# *SICStus Prolog* compatible

	getenv/2
	setenv/2
	unsetenv/1

	directory_files/2
	delete_file/1
	exists_file/1
	rename_file/2
	copy_file/2
	time_file/2
	size_file/2
	exists_directory/1
	make_directory/1
	make_directory_path/1
	delete_directory/1
	working_directory/2
	chdir/1
	absolute_file_name/[2,3]	# expand(Bool) & relative_to(file) options
	is_absolute_file_name/1
	prolog_to_os_filename/2		# '/' <-> '\' on Windows, unify elsewhere
	access_file/2
	set_stream/2				# only supports alias/1 & type/1 property

	recorda/2-3
	recordz/2-3
	recorded/2-3
	current_key/1
	instance/2
	erase/1

	print_message/2				# format(F,A) and ISO error terms only

	string_upper/2
	string_lower/2
	atom_upper/2
	atom_lower/2
	upcase_atom/2
	downcase_atom/2
	atom_string/2
	string_chars/2				# string_chars(?string,?list)
	string_code/3				# string_code(?integer,+string,?integer)
	string_to_atom/2			# string_to_atom(?string,?atom)
	number_string/2				# number_string(?number,?string)
	term_string/2				# term_string(?term,?string)
	term_string/3				# term_string(?term,?string,+list)

	popcount/1                  # function returning number of 1 bits
	lsb/1                       # function returning the least significant bit of a positive integer (count from zero)
	msb/1                       # function returning the most significant bit of a positive integer (count from zero)
	log10/1                     # function returning log10 of arg
	now/1                       # now(-integer) Unix epoch in whole secs
	get_time/1                  # get_time(-float) Unix epoch in secs
	wall_time/1                 # wall_time(-float) elapsed clock time in secs
	cpu_time/1                  # cpu_time(-float) elapsed CPU time in secs

	posix_strftime/3			# posix_strftime(+format,-string,+tm(NNN,...))
	posix_strptime/3			# posix_strptime(+format,+string,-tm(NNN,...))
	posix_mktime/2				# posix_mktime(+tm(NNN,...),-seconds)
	posix_gmtime/2				# posix_gmtime(+seconds,-tm(NNN,...))
	posix_localtime/2			# posix_localtime(+seconds,-tm(NNN,...))
	posix_ctime/2				# posix_time(+seconds,-atom)
	posix_time/1				# posix_time(-seconds)
	posix_getpid/1				# posix_pid(-pid)
	posix_getppid/1				# posix_ppid(-pid)
	posix_fork/1				# posix_fork(-pid)


	current_key/1
	string_concat/3				# string_concat(?string,?string,?string)
	string_length/2
	sleep/1                     # sleep time in secs
	split/4                     # split(+string,+sep,?left,?right)
	shell/1
	shell/2
	date_time/6
	date_time/7
	loadfile/2                  # loadfile(+filename,-string)
	savefile/2                  # savefile(+filename,+string)
	getfile/2                   # getfile(+filename,-strings)
	getfile/3                   # getfile(+filename,-strings,+opts)
	getline/1                   # getline(-string)
	getline/2                   # getline(+stream,-string)
	getline/3                   # getline(+stream,-string,+opts)
	getlines/1                  # getlines(-strings)
	getlines/2                  # getlines(+stream,-strings)
	getlines/3                  # getlines(+stream,-strings,+opts)

	open(stream(Str),...)       # with open/4 reopen a stream
	open(F,M,S,[mmap(Ls)])      # with open/4 mmap() the file to Ls
	open(F,M,S,[encoding(E)])   # with open/4 only UTF-8, see below

	reset/3						# parser_reset(:goal,?ball,-cont)
	shift/1						# shift(+ball)

	term_variables/3
	replace/4                   # replace(+string,+old,+new,-string)

Where `getlines/3` supports `terminator(+Bool)` to keep the line
terminator or not (default). Also `empty(+Bool)` to end with the first
empty line or not (default), this can be useful for loading a list
of headers in an HTTP response.

Text files are always *UTF-8*. For *SWI-Prolog* compatibility the
*encoding(E)* option takes the names *utf8*, *'UTF-8'*, *text*, *ascii*
and *'US-ASCII'*, none of which changes anything, and *octet* along with
*type(binary)*. Any other is a domain_error, as its text would be misread.

Note: consult/1 and load_files/2 support lists of files as args. Also
support loading into modules eg. *consult(MOD:FILE-SPEC)*. Consulting a
module file, on the command line or by consult/1 or ensure_loaded/1,
imports its exports as use_module/1 does, except over a predicate the
loader defines itself. ensure_loaded/1 is also a goal, as in *SWI-Prolog*,
and reads a file only if it is not loaded yet.

With the option *stream(S)* load_files/2 loads the rest of the text of S as
the source named by its first argument, *Id* or *MOD:Id*, as *SWI-Prolog*
does. *Id* need not be a file. Loading it again takes out what was loaded
before under that name, and S is left open, at its end. Other options are
ignored.

Use these *POSIX* system calls for interprocess creation and
communication...

	popen/3                     # popen(+cmd,+mode,--stream)
	popen/4                     # popen(+cmd,+mode,--stream,+opts)
	pclose/1                    # pclose(+stream)

For example...

```console
tpl -g "popen('ps -a',read,S,[]),getlines(S,Ls),pclose(S),maplist(println,Ls),halt"
	PID   TTY      TIME     CMD
	2806  tty2     00:00:00 gnome-session-b
	31645 pts/0    00:00:00 tpl
	31646 pts/0    00:00:00 sh
	31647 pts/0    00:00:00 ps
```

For process creation, on POSIX systems and Windows, use these *SWI-Prolog* compatible calls...

	process_create/3			# process_create(+cmd,+args,+opts)
	process_wait/3				# process_wait(+pid,-status,+opts)
	process_wait/2				# process_wait(+pid,-status)
	process_kill/2				# process_kill(+pid,+signal)
	process_kill/1				# process_kill(+pid)

For example...

```console
	?- process_create('ls',['-l'],[process(Pid)]),process_wait(Pid,_).
	total 2552
	   4 -rw-rw-r-- 1 andrew andrew    1813 Aug 25 10:18 ATTRIBUTION
	   4 -rw-rw-r-- 1 andrew andrew    1093 Aug 25 10:18 LICENSE
	   8 -rw-rw-r-- 1 andrew andrew    7259 Sep 18 18:27 Makefile
	  24 -rw-rw-r-- 1 andrew andrew   23709 Sep 19 08:56 README.md
	   4 -rw-rw-r-- 1 andrew andrew      28 Aug 25 10:18 _config.yml
	   4 drwxrwxr-x 2 andrew andrew    4096 Sep 17 10:41 docs
	   4 drwxrwxr-x 2 andrew andrew    4096 Sep 18 21:29 library
	   4 drwxrwxr-x 2 andrew andrew    4096 Sep  3 13:02 samples
	   4 drwxrwxr-x 6 andrew andrew    4096 Sep 19 09:38 src
	   4 drwxrwxr-x 5 andrew andrew    4096 Sep 14 20:49 tests
	1448 -rwxrwxr-x 1 andrew andrew 1478712 Sep 19 09:38 tpl
	   8 -rw-rw-r-- 1 andrew andrew    7671 Aug 25 10:18 tpl.c
	  16 -rw-rw-r-- 1 andrew andrew   13928 Sep 18 18:28 tpl.o
	  36 -rw-rw-r-- 1 andrew andrew   33862 Aug 25 10:18 trealla.png
	   Pid = 735602.
	?-
```

process_create/3's +cmd is an atom, which the system looks up in PATH
unless it names a file, or path(Exe), as in *SWI-Prolog*: Exe is looked
up in this process's PATH (on Windows also with each PATHEXT extension)
and the child is started by that full name, an existence_error naming
path(Exe) if there is none.

process_create/3's +opts accepts stdin(Std), stdout(Std) and stderr(Std),
where Std is one of std (share the OS-level stream, the default), null,
stream(Stream) (an already-open stream), pipe(Stream), or
pipe(Stream, StreamOptions) - a new Prolog stream connected to the
child's stream, which the caller must close/1 itself. StreamOptions
accepts type(text/binary) and encoding(+Encoding), matching what
*SWI-Prolog* documents for *SICStus* compatibility (Trealla is UTF-8
throughout, so encoding(E) has no effect, and takes only the names that
open/4's own encoding option does).

On Windows the arguments are quoted into one command line the way the C
runtime reads it back, a text pipe turns CRLF into LF, and process_kill
ends the process with TerminateProcess, process_wait then giving
killed(Signal) as it does elsewhere.

Note: read_term/[2,3] supports the positions(Start,End) and the
line_counts(Start,End) property options to report file information.
This is analogous to stream_property/2 use of position(Pos) and
line_count(Line) options.

Note: read_term, write_term & friends support the *json(Boolean)*
option to make more sympathetic support for JSON using the builtin
parsing and printing mechanisms.

Note: write_term & friends support the *priority(P)* option of *SWI-Prolog*
and *GNU Prolog*: the term is written in brackets when its operator's
priority is above P, as an argument's is above 999.


Library modules
===============

Load a module with *use_module(library(Name))*; only *library(lists)* is
there from the start. Most follow SWI-Prolog's or Scryer Prolog's
library of the same name. The foreign-library bindings need that C
library installed, and fail to load without it. *library(builtins)* and
*library(iso_ext)* are parts of the system, always loaded, and their
predicates are in the reference below.

Lists, sets and data structures:

	lists        member/2, append/3, nth0/3, nth1/3, last/2, reverse/2, sum_list/2,
	             max_list/2, permutation/2, maplist/2-8, foldl/4-6, include/3,
	             exclude/3, transpose/2, list_to_set/2 and friends; always loaded
	pairs        pairs_keys_values/3, pairs_keys/2, pairs_values/2,
	             group_pairs_by_key/2, map_list_to_pairs/3
	ordsets      ordered sets as sorted lists: ord_union/3, ord_subtract/3,
	             ord_intersection/3, ord_memberchk/2, ord_subset/2 ...
	assoc        AVL trees: list_to_assoc/2, put_assoc/4, get_assoc/3,
	             del_assoc/4, assoc_to_list/2, max_assoc/3 ...
	rbtrees      red-black trees: rb_new/1, rb_insert/4, rb_lookup/3, rb_delete/3,
	             rb_visit/2, list_to_rbtree/2 ...
	ugraphs      unweighted graphs as Vertex-Neighbours lists: vertices_edges_to_ugraph/3,
	             add_edges/3, reachable/3, top_sort/2, transitive_closure/2 ...
	aggregate    aggregate_all/3,4 and aggregate/3,4 as in SWI-Prolog: count, sum, max, min,
	             max/min with a witness, bag, set and compound templates; foldall/4, foreach/2
	gensym       gensym/2 and reset_gensym/1, unique atoms by counter

Constraints and coroutining:

	clpz         integer constraints (Scryer's CLP(ℤ)): #=/2, #</2, in/2, ins/2,
	             all_different/1, sum/3, tuples_in/2, label/1, labeling/2 ...
	clpfd        clpz under the name and predicates of SWI's library(clpfd), for programs
	             written for it; chain/2 takes the list first, as there
	clpb         Boolean constraints: sat/1, taut/2, labeling/1, sat_count/2,
	             weighted_maximum/3
	dif          dif/2, sound disequality
	freeze       freeze/2 and frozen/2, a goal delayed until a variable is bound
	when         when/2, a goal delayed until nonvar/ground conditions hold
	reif         reified if_/3, (=)/3, (;)/3, dif/3, tfilter/3, tpartition/4,
	             memberd_t/3 for monotonic, deterministic list code
	atts         put_attr/3, get_attr/3, del_attr/2 and the attribute/1 declaration,
	             for writing attributed-variable constraints: an attribute is the
	             declaring module's own, as in Scryer
	si           sufficiently-instantiated type tests: atom_si/1, integer_si/1,
	             list_si/1, chars_si/1, dif_si/2, when_si/2 ...

Higher-order and control:

	yall         lambdas: [X,Y]>>Goal and Free/[X]>>Goal, copied per call
	lambda       Ulrich Neumerkel's lambdas: \X^Goal and Free+\X^Goal
	tabling      the table/1 directive: memoized, left-recursion-safe predicates,
	             answer subsumption modes, incremental tabling, well-founded
	             negation with tnot/1 and undefined/0; see Tabling above
	tables       XSB-style table maintenance and inspection: abolish_table_pred/1,
	             get_calls/3, get_returns/2, tfindall/3 ...
	concurrent   futures over tasks: future/3, await/2, future_all/2, future_any/2,
	             future_cancel/1
	actors       Erlang-style actors on tasks or threads under one kind of Pid:
	             actor_spawn/2,3, actor_send/2, actor_recv/1,2, actor_monitor/2,
	             actor_call/3, actor_send_after/4, supervisor_start/2 ...
	gen_server   Erlang's gen_server over actors: gen_server_start/3,4,
	             gen_server_call/3,4, gen_server_cast/2, gen_server_stop/1,3 ...
	gen_statem   Erlang's gen_statem over actors: gen_statem_start/3,4,
	             gen_statem_call/3,4, gen_statem_cast/2, gen_statem_stop/1,3 ...
	webnodes     Erlang-style nodes over ws:// and wss://, so actors talk across
	             processes: node_start/1, Id@Node and Name@Node Pids, process
	             groups pg_join/2,3, pg_members/2 ... (library(actors/webnodes))
	sandbox      safe_goal/1, safe_call/1-8, safe_load/2: run untrusted code
	             with SWI-Prolog's safe_primitive hooks
	error        must_be/2, can_be/2 and the error-throwing helpers type_error/2,
	             domain_error/2, instantiation_error/0 ...
	debug        Scryer's debugging aids: $Goal traces a call, $-Goal portrays its
	             exceptions, *Goal generalizes it away
	quads        run_quads/0: check "?- Goal. Answer" test quads in loaded source

Text, grammars and I/O:

	format       format_//2, format strings as a DCG, and portray_clause/1,
	             listing/1 (Scryer's)
	prolog_format  format_spec/2 and format_types/2: what a format string asks for
	charsio      char_type/2, get_line_to_chars/3, get_n_chars/3, get_single_char/1
	pio          phrase_from_file/2,3 and phrase_from_stream/2: DCGs over a file read
	             lazily, where a grammar ending in Scryer's ...@ //0 leaves the rest
	             unread; phrase_to_file/2,3 and phrase_to_stream/2
	abnf         the RFC 5234 core rules as nonterminals: abnf_alpha//1,
	             abnf_digit//1, abnf_crlf//0, abnf_wsp//0 ...
	json         json_chars//1, JSON text to and from pairs/1, list/1, string/1 terms
	             (reading text nested past 1000 levels raises
	             representation_error(max_json_depth); writing has no limit,
	             and gives a rational as the nearest float),
	             and json_canonical//1, such a term as RFC 8785 (JCS) text, to sign
	sgml         XML and HTML as element/3 terms: load_xml/3, load_html/3, XPath
	             queries with xml_xpath/3,4, xml_write/3; needs libxml2
	unicode      normal forms (unicode_nfc/2 ...), case folding, unicode_map/3,
	             character properties, atom_graphemes/2 and string_graphemes/2;
	             needs utf8proc
	pcre         Perl-compatible regular expressions: re_match/2,3, re_matchsub/3,4,
	             re_foldl/6, re_split/3,4, re_replace/4,5; needs PCRE2
	time         current_time/1 and format_time//2
	tty          terminal control: tty_size/2, tty_goto/2, tty_clear/0, menu/3
	arithmetic   lsb/2, msb/2, popcount/2, number_to_rational/2,
	             rational_numerator_denominator/3
	random       maybe/0-2, random_integer/3, set_random/1
	crypto       file hashes, Ed25519 and X25519 over the TLS library, and named elliptic
	             curves in Prolog: crypto_file_hash/3, ed25519_sign/4, curve25519_scalar_mult/3,
	             crypto_curve_scalar_mult/4 ...; see Crypto functions
	uuid         uuidv4/1, uuidv4_string/1, uuid_string/2

Files, networking and the system:

	filesex      directory_file_path/3, relative_file_name/3, ensure_directory/1,
	             copy_directory/2, delete_directory_and_contents/1, chmod/2 ...
	syslog       openlog/3, syslog/2,3, closelog/0
	socket       SWI-Prolog's sockets: tcp_socket/1, tcp_connect/2-4, tcp_bind/2,
	             tcp_listen/2, tcp_accept/3, udp_send/4, udp_receive/4,
	             host_address/3, ip_class/2 ... (a subset on freestanding builds)
	sockets      Scryer's: socket_client_open/3, socket_server_open/3,
	             socket_server_accept/4
	http         the HTTP client and server below together; see HTTP 1.1
	http_open    http_open/3, a URL as a stream (library(http/http_open))
	http_client  http_get/3, http_post/4, http_put/4, http_patch/4,
	             http_delete/3, http_read_data/3 (library(http/http_client))
	http_server  http_server/2 and http_stop_server/2, with routing from
	             http_dispatch: http_handler/3, http_redirect/3, http_404/2,
	             http_switch_protocol/2 for websockets and the like,
	             http_spawn/2 and http_stream_reply/2
	             (library(http/http_server), library(http/thread_httpd),
	             library(http/http_dispatch))
	websocket    WebSockets over ws:// and wss://: http_open_websocket/3,
	             http_upgrade_to_websocket/3, ws_send/2, ws_receive/2,3,
	             ws_close/3 (library(http/websocket))
	uri          RFC 3986 URIs: uri_components/2, uri_resolve/3,
	             uri_normalized/2, uri_encoded/3, uri_query_components/2 ...
	url          www_form_encode/2
	tftp         TFTP client and server: tftp_get/3,4, tftp_put/3,4, tftp_serve/2,3
	llm          large language models over the OpenAI-style HTTP API of llama.cpp's
	             llama-server, Ollama and hosted services: llm_ask/2,3, llm_chat/3,
	             tool calls run by llm_agent/4, grammar and JSON-schema replies,
	             embeddings
	mcp          the same tools served to MCP hosts over stdio or HTTP: mcp_serve/3
	a2a          a goal or a model with tools served to A2A (Agent2Agent) clients
	             over JSON-RPC and HTTP+JSON: a2a_serve/3, a2a_ask/2,
	             a2a_artifact/2,3 ...;
	             other agents called: a2a_send/4, a2a_stream/4, a2a_actor/2,
	             a2a_tool/2 ...
	sqlite3      sqlite3_query/4 over SQLite, sqlite3_exec/3 giving each row to a
	             closure; needs libsqlite3
	duckdb       DuckDB analytical SQL, in memory or a file, over CSV and Parquet:
	             duck_open/2, duck_query/3,4 with typed rows, duck_transaction/2;
	             needs libduckdb
	postgres     PostgreSQL client: pg_connect/2, pg_query/3,4 with typed rows and
	             $1 parameters, pg_transaction/2; needs libpq
	zmq          ZeroMQ messaging: zmq_open/3, zmq_bind/2, zmq_connect/2,
	             zmq_send/2,3, zmq_recv/2,3, multipart, pub-sub; needs libzmq
	curl         curl_easy_* over libcurl, curlopt/3 for option numbers,
	             curl_easy_perform/3 giving the body to a closure

Numerics and graphics (foreign libraries):

	gsl          the GNU Scientific Library: vectors, matrices, linear algebra,
	             eigensystems, statistics, special functions, distributions,
	             FFT, splines, and integrate/4,5, deriv/3,4, root/4, minimize/5
	             over a closure; needs GSL
	glpk         linear and mixed-integer programming: lp_solve/3,4 binds Prolog
	             variables to an optimum, lp_solve_file/3 reads LP or MPS files;
	             needs GLPK
	nlopt        nonlinear optimization: nlopt_minimize/4,5 and nlopt_maximize/4,5 of a
	             closure, bounds and constraints, local and global algorithms;
	             needs NLopt
	igraph       graph algorithms on edge lists and ugraphs: centrality, components,
	             communities, shortest paths, flows, cliques, colouring,
	             isomorphism, topological sort; needs igraph 1.0
	graphviz     graph drawing: graphviz_render/4 to SVG and other text,
	             graphviz_render_file/4 to PNG, PDF ..., graphviz_layout/3 for
	             positions, graphviz_dot/3; needs Graphviz
	plplot       2D and 3D scientific plots; needs PLplot
	cairo        vector drawing to PNG, SVG and PDF: cairo_png/4, cairo_svg/4,
	             cairo_pdf/4 around the cairo_* functions; needs cairo
	raylib       games and interactive graphics, raylib and raymath; needs raylib
	janus        call Python from Prolog: py_call/2,3, py_iter/2 ...; see
	             Python interface (Janus) below

<!-- BEGIN GENERATED PREDICATE REFERENCE -->

Predicate reference
===================

705 predicates — 182 ISO, 64 evaluable. Generated by
`util/gen_reference.py` from `help/0` in the built binary, so it cannot
drift from the build. Regenerate on release rather than editing by hand.

Jump to: [Core & terms](#core--terms) · [Control](#control) · [Arithmetic](#arithmetic) · [Streams & I/O](#streams--io) · [Formatting](#formatting) · [Database](#database) · [Sorting](#sorting) · [Engines](#engines) · [Attributed variables](#attributed-variables) · [Threads](#threads) · [Coroutining](#coroutining) · [Operating system](#operating-system) · [POSIX time](#posix-time) · [Regular expressions](#regular-expressions) · [CSV](#csv) · [Foreign function interface](#foreign-function-interface) · [library(actors)](#libraryactors) · [library(arithmetic)](#libraryarithmetic) · [library(builtins)](#librarybuiltins) · [library(concurrent)](#libraryconcurrent) · [library(freeze)](#libraryfreeze) · [library(gen_server)](#librarygenserver) · [library(gen_statem)](#librarygenstatem) · [library(iso_ext)](#libraryisoext) · [library(lists)](#librarylists) · [library(sandbox)](#librarysandbox) · [library(sqlite3)](#librarysqlite3) · [library(tty)](#librarytty) · [Other](#other)

### Core & terms

<details markdown="1">
<summary>109 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `:/2` | `:(+atom,:callable)` | ISO |
| `=/2` | `=(+term,+term)` | ISO |
| `=../2` | `=..(+term,?list)` | ISO |
| `acyclic_term/1` | `acyclic_term(+term)` | ISO |
| `arg/3` | `arg(+integer,+term,?term)` | ISO |
| `atom/1` | `atom(+term)` | ISO |
| `atom_chars/2` | `atom_chars(?atom,?list)` | ISO |
| `atom_codes/2` | `atom_codes(?atom,?list)` | ISO |
| `atom_concat/3` | `atom_concat(+atom,+atom,?atom)` | ISO |
| `atom_length/2` | `atom_length(+atom,?integer)` | ISO |
| `atom_lower/2` | `atom_lower(?atom,?atom)` |  |
| `atom_upper/2` | `atom_upper(?atom,?atom)` |  |
| `atomic/1` | `atomic(+term)` | ISO |
| `atomic_concat/3` | `atomic_concat(+atomic,+atomic,?atomic)` |  |
| `atomic_list_concat/2` | `atomic_list_concat(+list,?atom)` |  |
| `atomic_list_concat/3` | `atomic_list_concat(?list,+atomic,?atom)` |  |
| `base64/3` | `base64(?string,?string,+list)` |  |
| `between/3` | `between(+integer,+integer,?integer)` |  |
| `call_nth/2` | `call_nth(:callable,+integer)` |  |
| `callable/1` | `callable(+term)` | ISO |
| `can_be/2` | `can_be(+atom,+term,)` |  |
| `can_be/4` | `can_be(+term,+atom,+term,?any)` |  |
| `char_code/2` | `char_code(?atom,?integer)` | ISO |
| `compare/3` | `compare(+atom,+term,+term)` | ISO |
| `compound/1` | `compound(+term)` | ISO |
| `copy_term/2` | `copy_term(+term,?term)` | ISO |
| `copy_term_nat/2` | `copy_term_nat(+term,?term)` |  |
| `copy_term_with_attributes/2` | `copy_term_with_attributes(+term,?term)` |  |
| `crypto_context_hash/2` | `crypto_context_hash(+blob,?string)` |  |
| `crypto_context_new/2` | `crypto_context_new(-blob,?list)` |  |
| `crypto_data_context/3` | `crypto_data_context(+term,+blob,-blob)` |  |
| `crypto_data_decrypt/6` | `crypto_data_decrypt(+term,+atom,+term,+term,-string,+list)` |  |
| `crypto_data_encrypt/6` | `crypto_data_encrypt(+term,+atom,+term,+term,-string,+list)` |  |
| `crypto_data_hash/3` | `crypto_data_hash(?string,?string,?list)` |  |
| `crypto_data_hkdf/4` | `crypto_data_hkdf(+term,+integer,-list,+list)` |  |
| `crypto_n_random_bytes/2` | `crypto_n_random_bytes(+integer,-codes)` |  |
| `crypto_open_hash_stream/3` | `crypto_open_hash_stream(+stream,--stream,?list)` |  |
| `crypto_password_hash/2` | `crypto_password_hash(+term,?atom)` |  |
| `crypto_password_hash/3` | `crypto_password_hash(+term,-atom,+list)` |  |
| `crypto_stream_hash/2` | `crypto_stream_hash(+stream,?string)` |  |
| `current_module/1` | `current_module(-atom)` |  |
| `current_predicate/1` | `current_predicate(+predicate_indicator)` | ISO |
| `current_rule/1` | `current_rule(-term)` | ISO |
| `cyclic_term/1` | `cyclic_term(+term)` |  |
| `discontiguous/1` | `discontiguous(+term)` |  |
| `duplicate_term/2` | `duplicate_term(+term,?term)` |  |
| `dynamic/1` | `dynamic(+term)` |  |
| `ecdsa_sign/4` | `ecdsa_sign(+term,+string,-string,+list)` |  |
| `ecdsa_verify/4` | `ecdsa_verify(+term,+string,+string,+list)` |  |
| `findall/3` | `findall(+term,:callable,-list)` | ISO |
| `findnsols/4` | `findnsols(+integer,+term,:callable,?list)` |  |
| `functor/3` | `functor(?term,?atom,?integer)` | ISO |
| `garbage_collect/0` | `garbage_collect` |  |
| `ground/1` | `ground(+term)` | ISO |
| `hash_atom/2` | `hash_atom(+list,-atom)` |  |
| `help/0` | `help` |  |
| `help/1` | `help(+predicate_indicator)` |  |
| `help/2` | `help(+predicate_indicator,+atom)` |  |
| `hex_bytes/2` | `hex_bytes(?string,?list)` |  |
| `hex_chars/2` | `hex_chars(?integer,?string)` |  |
| `hmac_sha/4` | `hmac_sha(+string,+string,-list,+list)` |  |
| `is_bigint/1` | `is_bigint(+term)` |  |
| `is_list/1` | `is_list(+term)` |  |
| `is_list_or_partial_list/1` | `is_list_or_partial_list(+term)` |  |
| `is_partial_list/1` | `is_partial_list(+term)` |  |
| `limit/2` | `limit(+integer,:callable)` |  |
| `list/1` | `list(+term)` |  |
| `load_text/2` | `load_text(+string,+list)` |  |
| `meta_predicate/1` | `meta_predicate(+term)` |  |
| `module_help/1` | `module_help(+atom)` |  |
| `module_help/2` | `module_help(+atom,+predicate_indicator)` |  |
| `module_help/3` | `module_help(+atom,+predicate_indicator,+atom)` |  |
| `module_info/2` | `module_info(+atom,-list)` |  |
| `multifile/1` | `multifile(+term)` |  |
| `must_be/2` | `must_be(+atom,+term)` |  |
| `must_be/4` | `must_be(+term,+atom,+term,?any)` |  |
| `nonvar/1` | `nonvar(+term)` | ISO |
| `number/1` | `number(+term)` | ISO |
| `number_chars/2` | `number_chars(?number,?list)` | ISO |
| `number_codes/2` | `number_codes(?number,?list)` | ISO |
| `numlist/3` | `numlist(+integer,+integer,?list)` |  |
| `octal_chars/2` | `octal_chars(?integer,?string)` |  |
| `offset/2` | `offset(+integer,+callable)` |  |
| `op/3` | `op(?integer,?atom,+atom)` | ISO |
| `prolog_load_context/2` | `prolog_load_context(+atom,?term)` |  |
| `repeat/0` | `repeat` | ISO |
| `replace/4` | `replace(+string,+string,+string,-string)` |  |
| `rsa_private_decrypt/4` | `rsa_private_decrypt(+term,+string,-string,+list)` |  |
| `rsa_private_encrypt/4` | `rsa_private_encrypt(+term,+string,-string,+list)` |  |
| `rsa_public_decrypt/4` | `rsa_public_decrypt(+term,+string,-string,+list)` |  |
| `rsa_public_encrypt/4` | `rsa_public_encrypt(+term,+string,-string,+list)` |  |
| `rsa_sign/4` | `rsa_sign(+term,+string,-string,+list)` |  |
| `rsa_verify/4` | `rsa_verify(+term,+string,+string,+list)` |  |
| `set_prolog_flag/2` | `set_prolog_flag(+atom,+term)` | ISO |
| `sha_hash/3` | `sha_hash(+string,-list,+list)` |  |
| `source_info/2` | `source_info(+predicate_indicator,-list)` |  |
| `split/4` | `split(+string,+string,?string,?string)` |  |
| `split_string/4` | `split_string(+string,+atom,+atom,-list)` |  |
| `statistics/0` | `statistics` |  |
| `statistics/2` | `statistics(+atom,-term)` |  |
| `string_codes/2` | `string_codes(+string,-list)` |  |
| `string_concat/3` | `string_concat(?string,?string,?string)` |  |
| `string_length/2` | `string_length(+string,?integer)` |  |
| `string_lower/2` | `string_lower(?string,?string)` |  |
| `string_upper/2` | `string_upper(?string,?string)` |  |
| `strip_module/3` | `strip_module(+callable,?atom,?callable)` |  |
| `sub_atom/5` | `sub_atom(+atom,?before,?length,?after,?atom)` | ISO |
| `sub_string/5` | `sub_string(+character_list,?before,?length,?after,?character_list)` | ISO |
| `term_hash/2` | `term_hash(+term,?integer)` |  |
| `term_singletons/2` | `term_singletons(+term,-list)` |  |
| `term_variables/2` | `term_variables(+term,-list)` | ISO |
| `trace/0` | `trace` |  |
| `unifiable/3` | `unifiable(+term,+term,-list)` |  |
| `unify_with_occurs_check/2` | `unify_with_occurs_check(+term,+term)` | ISO |
| `urlenc/3` | `urlenc(?string,?string,+list)` |  |
| `use_module/1` | `use_module(+term)` |  |
| `use_module/2` | `use_module(+term,+list)` |  |
| `using/0` | `using` |  |
| `uuid/1` | `uuid(-string)` |  |
| `var/1` | `var(+term)` | ISO |

</details>

### Control

<details markdown="1">
<summary>25 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `!/0` | `!` | ISO |
| `*->/2` | `*->(:callable,:callable)` |  |
| `,/2` | `,(:callable,:callable)` | ISO |
| `->/2` | `->(:callable,:callable)` | ISO |
| `;/2` | `;(:callable,:callable)` | ISO |
| `abort/0` | `abort` |  |
| `call/1` | `call(:callable)` | ISO |
| `call/2` | `call(:callable,?term)` | ISO |
| `call/3` | `call(:callable,?term,term)` | ISO |
| `call/4` | `call(:callable,?term,?term,?term)` | ISO |
| `call/5` | `call(:callable,?term,?term,?term,?term)` | ISO |
| `call/6` | `call(:callable,?term,?term,?term,?term,?term)` | ISO |
| `call/7` | `call(:callable,?term,?term,?term,?term,?term,?term)` | ISO |
| `call/8` | `call(:callable,?term,?term,?term,?term,?term,?term,?term)` | ISO |
| `catch/3` | `catch(:callable,?term,:callable)` | ISO |
| `fail/0` | `fail` | ISO |
| `false/0` | `false` | ISO |
| `forall/2` | `forall(:callable,:callable)` |  |
| `if/3` | `if(:callable,:callable,:callable)` |  |
| `ignore/1` | `ignore(:callable)` |  |
| `once/1` | `once(:callable)` | ISO |
| `reset/3` | `reset(:callable,?term,-term)` |  |
| `shift/1` | `shift(+term)` |  |
| `throw/1` | `throw(+term)` | ISO |
| `true/0` | `true` | ISO |

</details>

### Arithmetic

<details markdown="1">
<summary>83 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `///2` | `//(+integer,+integer,-integer)` | ISO evaluable |
| `//2` | `/(+number,+number,-float)` | ISO evaluable |
| `*/2` | `*(+number,+number,-number)` | ISO evaluable |
| `**/2` | `**(+number,+number,-float)` | ISO evaluable |
| `+/1` | `+(+number,-number)` | ISO evaluable |
| `+/2` | `+(+number,+number,-number)` | ISO evaluable |
| `-/1` | `-(+number,-number)` | ISO evaluable |
| `-/2` | `-(+number,+number,-number)` | ISO evaluable |
| `</2` | `<(+number,+number)` | ISO |
| `<</2` | `<<(+integer,+integer,-integer)` | ISO evaluable |
| `=:=/2` | `=:=(+number,+number)` | ISO |
| `=</2` | `=<(+number,+number)` | ISO |
| `==/2` | `==(+term,+term)` | ISO |
| `>/2` | `>(+number,+number)` | ISO |
| `>=/2` | `>=(+number,+number)` | ISO |
| `>>/2` | `>>(+integer,+integer,-integer)` | ISO evaluable |
| `@</2` | `@<(+term,+term)` | ISO |
| `@=</2` | `@=<(+term,+term)` | ISO |
| `@>/2` | `@>(+term,+term)` | ISO |
| `@>=/2` | `@>=(+term,+term)` | ISO |
| `^/2` | `^(+number,+number,-integer)` | ISO evaluable |
| `abs/1` | `abs(+number,-number)` | ISO evaluable |
| `acos/1` | `acos(+number,-float)` | ISO evaluable |
| `acosh/1` | `acosh(+number,-float)` | evaluable |
| `asin/1` | `asin(+number,-float)` | ISO evaluable |
| `asinh/1` | `asinh(+number,-float)` | evaluable |
| `atan/1` | `atan(+number,-float)` | ISO evaluable |
| `atan2/2` | `atan2(+number,+number,-float)` | ISO evaluable |
| `atanh/1` | `atanh(+number,-float)` | evaluable |
| `ceiling/1` | `ceiling(+float,-integer)` | ISO evaluable |
| `copysign/2` | `copysign(+number,+number,-number)` | evaluable |
| `cos/1` | `cos(+number,-float)` | ISO evaluable |
| `cosh/1` | `cosh(+number,-float)` | evaluable |
| `denominator/1` | `denominator(+rational,-integer)` | evaluable |
| `div/2` | `div(+integer,+integer,-integer)` | ISO evaluable |
| `divmod/4` | `divmod(+integer,+integer,?integer,?integer)` |  |
| `e/0` | `e` | ISO evaluable |
| `epsilon/0` | `epsilon` | ISO evaluable |
| `erf/1` | `erf(+number,-float)` | evaluable |
| `erfc/1` | `erfc(+number,-float)` | evaluable |
| `exp/1` | `exp(+number,-float)` | ISO evaluable |
| `float/1` | `float(+number)` | ISO |
| `float_fractional_part/1` | `float_fractional_part(+float,-float)` | ISO evaluable |
| `float_integer_part/1` | `float_integer_part(+float,-integer)` | ISO evaluable |
| `floor/1` | `floor(+float,-integer)` | ISO evaluable |
| `gcd/2` | `gcd(+integer,+integer,-integer)` | evaluable |
| `get_seed/1` | `get_seed(-integer)` |  |
| `integer/1` | `integer(+number)` | ISO |
| `is/2` | `is(?number,+number)` | ISO |
| `log/1` | `log(+number,-float)` | ISO evaluable |
| `log/2` | `log(+number,+number,-float)` | evaluable |
| `log10/1` | `log10(+number,-float)` | evaluable |
| `lsb/1` | `lsb(+integer,-integer)` | evaluable |
| `max/2` | `max(+number,+number,-number)` | ISO evaluable |
| `min/2` | `min(+number,+number,-number)` | ISO evaluable |
| `mod/2` | `mod(+integer,+integer,-integer)` | ISO evaluable |
| `msb/1` | `msb(+integer,-integer)` | evaluable |
| `numerator/1` | `numerator(+rational,-integer)` | evaluable |
| `pi/0` | `pi` | ISO evaluable |
| `popcount/1` | `popcount(+integer,-integer)` | evaluable |
| `powm/3` | `powm(+integer,+integer,+integer,-integer)` | evaluable |
| `rand/0` | `rand` | evaluable |
| `rand/1` | `rand(?integer)` |  |
| `random/1` | `random(?integer)` |  |
| `random_between/3` | `random_between(?integer,?integer,-integer)` |  |
| `random_float/0` | `random_float` | evaluable |
| `random_integer/0` | `random_integer` | evaluable |
| `rational/1` | `rational(+term)` |  |
| `rationalize/1` | `rationalize(+number,-number)` | evaluable |
| `rdiv/2` | `rdiv(+integer,+integer,-rational)` | evaluable |
| `rem/2` | `rem(+integer,+integer,-integer)` | ISO evaluable |
| `round/1` | `round(+float,-integer)` | ISO evaluable |
| `set_seed/1` | `set_seed(+integer)` |  |
| `setrand/1` | `setrand(+integer)` |  |
| `sign/1` | `sign(+number,-number)` | ISO evaluable |
| `sin/1` | `sin(+number,-float)` | ISO evaluable |
| `sinh/1` | `sinh(+number,-float)` | evaluable |
| `sqrt/1` | `sqrt(+number,-float)` | ISO evaluable |
| `srandom/1` | `srandom(+integer)` |  |
| `tan/1` | `tan(+number,-float)` | ISO evaluable |
| `tanh/1` | `tanh(+number,-float)` | evaluable |
| `truncate/1` | `truncate(+float,-integer)` | ISO evaluable |
| `xor/2` | `xor(+integer,+integer,-integer)` | ISO evaluable |

</details>

### Streams & I/O

<details markdown="1">
<summary>109 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `absolute_file_name/3` | `absolute_file_name(+source_sink,-atom,+list)` |  |
| `access_file/2` | `access_file(+source_sink,+atom)` |  |
| `at_end_of_stream/0` | `at_end_of_stream` | ISO |
| `at_end_of_stream/1` | `at_end_of_stream(+stream)` | ISO |
| `chdir/1` | `chdir(+source_sink)` |  |
| `close/1` | `close(+stream)` | ISO |
| `close/2` | `close(+stream,+opts)` | ISO |
| `copy_file/2` | `copy_file(+source_sink,+source_sink)` |  |
| `current_error/1` | `current_error(--stream)` | ISO |
| `current_input/1` | `current_input(--stream)` | ISO |
| `current_output/1` | `current_output(--stream)` | ISO |
| `delete_directory/1` | `delete_directory(+source_sink)` |  |
| `delete_file/1` | `delete_file(+source_sink)` |  |
| `directory_files/2` | `directory_files(+source_sink,-list)` |  |
| `ensure_loaded/1` | `ensure_loaded(+term)` |  |
| `exists_directory/1` | `exists_directory(+source_sink)` |  |
| `exists_file/1` | `exists_file(+source_sink)` |  |
| `flush_output/0` | `flush_output` | ISO |
| `flush_output/1` | `flush_output(+stream)` | ISO |
| `get_byte/1` | `get_byte(-integer)` | ISO |
| `get_byte/2` | `get_byte(+stream,-integer)` | ISO |
| `get_char/1` | `get_char(-integer)` | ISO |
| `get_char/2` | `get_char(+stream,-integer)` | ISO |
| `get_code/1` | `get_code(-integer)` | ISO |
| `get_code/2` | `get_code(+stream,-integer)` | ISO |
| `getfile/2` | `getfile(+source_sink,-list)` |  |
| `getfile/3` | `getfile(+source_sink,-list,+list)` |  |
| `getline/1` | `getline(-atom)` |  |
| `getline/2` | `getline(+stream,-string)` |  |
| `getline/3` | `getline(+stream,-string,+list)` |  |
| `getlines/1` | `getlines(-list)` |  |
| `getlines/2` | `getlines(+stream,-list)` |  |
| `getlines/3` | `getlines(+stream,-list,+list)` |  |
| `is_absolute_file_name/1` | `is_absolute_file_name(+source_sink)` |  |
| `is_stream/1` | `is_stream(+term)` |  |
| `load_files/2` | `load_files(+atom,+list)` |  |
| `loadfile/2` | `loadfile(+source_sink,-atom)` |  |
| `make/0` | `make` |  |
| `make_directory/1` | `make_directory(+source_sink)` |  |
| `make_directory_path/1` | `make_directory_path(+source_sink)` |  |
| `nl/0` | `nl` | ISO |
| `nl/1` | `nl(+stream)` | ISO |
| `open/4` | `open(+source_sink,+mode,--stream,+list)` | ISO |
| `open_string/2` | `open_string(+string,--stream)` |  |
| `peek_byte/1` | `peek_byte(-integer)` | ISO |
| `peek_byte/2` | `peek_byte(+stream,-integer)` | ISO |
| `peek_char/1` | `peek_char(-integer)` | ISO |
| `peek_char/2` | `peek_char(+stream,-integer)` | ISO |
| `peek_code/1` | `peek_code(-integer)` | ISO |
| `peek_code/2` | `peek_code(+stream,-integer)` | ISO |
| `portray_clause/1` | `portray_clause(+term)` |  |
| `portray_clause/2` | `portray_clause(+stream,+term)` |  |
| `prolog_to_os_filename/2` | `prolog_to_os_filename(?atom,?atom)` |  |
| `put_byte/1` | `put_byte(+integer)` | ISO |
| `put_byte/2` | `put_byte(+stream,+integer)` | ISO |
| `put_char/1` | `put_char(+integer)` | ISO |
| `put_char/2` | `put_char(+stream,+integer)` | ISO |
| `put_code/1` | `put_code(+integer)` | ISO |
| `put_code/2` | `put_code(+stream,+integer)` | ISO |
| `read/1` | `read(-term)` | ISO |
| `read/2` | `read(+stream,-term)` | ISO |
| `read_file_to_string/3` | `read_file_to_string(+source_sink,-string,+options)` |  |
| `read_line_to_codes/2` | `read_line_to_codes(+stream,-list)` |  |
| `read_line_to_string/2` | `read_line_to_string(+stream,-string)` |  |
| `read_string/3` | `read_string(+stream,?integer,-string)` |  |
| `read_string/5` | `read_string(+stream,+string,+string,-integer,-string)` |  |
| `read_term/2` | `read_term(+stream,-term)` | ISO |
| `read_term/3` | `read_term(+stream,-term,+list)` | ISO |
| `read_term_from_atom/3` | `read_term_from_atom(+atom,?term,+list)` |  |
| `read_term_from_chars/3` | `read_term_from_chars(+string,?term,+list)` |  |
| `redo/1` | `redo(+integer)` |  |
| `redo/2` | `redo(+stream,+integer)` |  |
| `rename_file/2` | `rename_file(+source_sink,+source_sink)` |  |
| `savefile/2` | `savefile(+source_sink,+source_sink)` |  |
| `seeing/1` | `seeing(?term)` |  |
| `seen/0` | `seen` |  |
| `set_error/1` | `set_error(+stream)` | ISO |
| `set_input/1` | `set_input(+stream)` | ISO |
| `set_output/1` | `set_output(+stream)` | ISO |
| `set_stream/2` | `set_stream(+stream,+term)` | ISO |
| `set_stream_position/2` | `set_stream_position(+stream,+integer)` | ISO |
| `size_file/2` | `size_file(+source_sink,-integer)` |  |
| `stream_property/2` | `stream_property(+stream,-compound)` | ISO |
| `tab/1` | `tab(+integer)` |  |
| `tab/2` | `tab(+stream,+integer)` |  |
| `telling/1` | `telling(?term)` |  |
| `time_file/2` | `time_file(+source_sink,-float)` |  |
| `told/0` | `told` |  |
| `unget_byte/1` | `unget_byte(+integer)` | ISO |
| `unget_byte/2` | `unget_byte(+stream,+integer)` | ISO |
| `unget_char/1` | `unget_char(+character)` | ISO |
| `unget_char/2` | `unget_char(+stream,+character)` | ISO |
| `unget_code/1` | `unget_code(+integer)` | ISO |
| `unget_code/2` | `unget_code(+stream,+integer)` | ISO |
| `unload_file/1` | `unload_file(+source_sink)` |  |
| `unload_files/1` | `unload_files(+atom)` |  |
| `working_directory/2` | `working_directory(-atom,+source_sink)` |  |
| `write/1` | `write(+term)` | ISO |
| `write/2` | `write(+stream,+term)` | ISO |
| `write_canonical/1` | `write_canonical(+term)` | ISO |
| `write_canonical/2` | `write_canonical(+stream,+term)` | ISO |
| `write_canonical_to_atom/3` | `write_canonical_to_atom(?atom,?term,+list)` |  |
| `write_canonical_to_chars/3` | `write_canonical_to_chars(?string,?term,+list)` |  |
| `write_term/2` | `write_term(+stream,+term)` | ISO |
| `write_term/3` | `write_term(+stream,+term,+list)` | ISO |
| `write_term_to_atom/3` | `write_term_to_atom(?atom,?term,+list)` |  |
| `write_term_to_chars/3` | `write_term_to_chars(?term,+list,?string)` |  |
| `writeq/1` | `writeq(+term)` | ISO |
| `writeq/2` | `writeq(+stream,+term)` | ISO |

</details>

### Formatting

<details markdown="1">
<summary>3 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `format/1` | `format(+string)` |  |
| `format/2` | `format(+string,+list)` |  |
| `format/3` | `format(+stream,+string,+list)` |  |

</details>

### Database

<details markdown="1">
<summary>14 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `abolish/1` | `abolish(+predicate_indicator)` | ISO |
| `abolish/2` | `abolish(+callable,+term)` |  |
| `asserta/1` | `asserta(+term)` | ISO |
| `asserta/2` | `asserta(+term,-string)` |  |
| `assertz/1` | `assertz(+term)` | ISO |
| `assertz/2` | `assertz(+term,-string)` |  |
| `clause/2` | `clause(+term,?term)` | ISO |
| `clause/3` | `clause(?term,?term,-string)` |  |
| `erase/1` | `erase(+string)` |  |
| `listing/0` | `listing` |  |
| `listing/1` | `listing(+predicate_indicator)` |  |
| `retract/1` | `retract(+term)` | ISO |
| `retractall/1` | `retractall(+term)` | ISO |
| `thread_local/1` | `thread_local(+term)` |  |

</details>

### Sorting

<details markdown="1">
<summary>4 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `keysort/2` | `keysort(+list,?list)` | ISO |
| `msort/2` | `msort(+list,?list)` |  |
| `sort/2` | `sort(+list,?list)` | ISO |
| `sort/4` | `sort(+integer,+atom,+list,?list)` |  |

</details>

### Engines

<details markdown="1">
<summary>7 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `engine_destroy/1` | `engine_destroy(+stream)` |  |
| `engine_fetch/1` | `engine_fetch(-term)` |  |
| `engine_next/2` | `engine_next(+stream,-term)` |  |
| `engine_post/2` | `engine_post(+stream,+term)` |  |
| `engine_self/1` | `engine_self(--stream)` |  |
| `engine_yield/1` | `engine_yield(+term)` |  |
| `is_engine/1` | `is_engine(+term)` |  |

</details>

### Attributed variables

<details markdown="1">
<summary>3 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `attribute/3` | `attribute(?atom,+atom,+integer)` |  |
| `get_atts/2` | `get_atts(@variable,-term)` |  |
| `put_atts/2` | `put_atts(@variable,+term)` |  |

</details>

### Threads

<details markdown="1">
<summary>24 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `is_thread/1` | `is_thread(+term)` |  |
| `message_queue_create/2` | `message_queue_create(-queue,+list)` |  |
| `message_queue_destroy/1` | `message_queue_destroy(+queue)` |  |
| `message_queue_property/2` | `message_queue_property(?queue,?term)` |  |
| `mutex_create/2` | `mutex_create(-mutex,+list)` |  |
| `mutex_destroy/1` | `mutex_destroy(+mutex)` |  |
| `mutex_lock/1` | `mutex_lock(+mutex)` |  |
| `mutex_property/2` | `mutex_property(?mutex,?term)` |  |
| `mutex_trylock/1` | `mutex_trylock(+mutex)` |  |
| `mutex_unlock/1` | `mutex_unlock(+mutex)` |  |
| `mutex_unlock_all/0` | `mutex_unlock_all` |  |
| `thread_cancel/1` | `thread_cancel(+thread)` |  |
| `thread_create/3` | `thread_create(:callable,--thread,+list)` |  |
| `thread_detach/1` | `thread_detach(+thread)` |  |
| `thread_exit/1` | `thread_exit(+term)` |  |
| `thread_get_message/2` | `thread_get_message(+queue,?term)` |  |
| `thread_get_message/3` | `thread_get_message(+queue,?term,+list)` |  |
| `thread_peek_message/2` | `thread_peek_message(+queue,?term)` |  |
| `thread_property/2` | `thread_property(?thread,?term)` |  |
| `thread_self/1` | `thread_self(-integer)` |  |
| `thread_send_message/2` | `thread_send_message(+queue,+term)` |  |
| `thread_signal/2` | `thread_signal(+thread,:callable)` |  |
| `thread_sleep/1` | `thread_sleep(+integer)` |  |
| `thread_yield/0` | `thread_yield` |  |

</details>

### Coroutining

<details markdown="1">
<summary>18 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `task_call/1` | `task_call(:callable)` |  |
| `task_call/2` | `task_call(:callable,?term)` |  |
| `task_call/3` | `task_call(:callable,?term,?term)` |  |
| `task_call/4` | `task_call(:callable,?term,?term,?term)` |  |
| `task_call/5` | `task_call(:callable,?term,?term,?term,?term)` |  |
| `task_call/6` | `task_call(:callable,?term,?term,?term,?term,?term)` |  |
| `task_call/7` | `task_call(:callable,?term,?term,?term,?term,?term,?term)` |  |
| `task_call/8` | `task_call(:callable,?term,?term,?term,?term,?term,?term,?term)` |  |
| `task_cancel/1` | `task_cancel(+integer)` |  |
| `task_create/2` | `task_create(:callable,-integer)` |  |
| `task_end_wait/0` | `task_end_wait` |  |
| `task_fork/0` | `task_fork` |  |
| `task_recv/1` | `task_recv(?term)` |  |
| `task_recv/2` | `task_recv(?term,+list)` |  |
| `task_self/1` | `task_self(-integer)` |  |
| `task_send/2` | `task_send(+integer,+term)` |  |
| `task_wait/0` | `task_wait` |  |
| `task_yield/0` | `task_yield` |  |

</details>

### Operating system

<details markdown="1">
<summary>21 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `busy/1` | `busy(+integer)` |  |
| `cpu_time/1` | `cpu_time(-integer)` |  |
| `date_time/6` | `date_time(-integer,-integer,-integer,-integer,-integer,-integer)` |  |
| `date_time/7` | `date_time(-integer,-integer,-integer,-integer,-integer,-integer,-integer)` |  |
| `get_time/1` | `get_time(-float)` |  |
| `get_unbuffered_char/1` | `get_unbuffered_char(?character)` |  |
| `get_unbuffered_code/1` | `get_unbuffered_code(?integer)` |  |
| `getenv/2` | `getenv(+atom,-atom)` |  |
| `now/1` | `now(-integer)` |  |
| `pclose/1` | `pclose(+stream)` |  |
| `popen/4` | `popen(+source_sink,+atom,--stream,+list)` |  |
| `process_create/3` | `process_create(+source_sink,+list,+list)` |  |
| `process_kill/1` | `process_kill(+integer)` |  |
| `process_kill/2` | `process_kill(+integer,+integer)` |  |
| `setenv/2` | `setenv(+atom,+atom)` |  |
| `shell/1` | `shell(+atom)` |  |
| `shell/2` | `shell(+atom,-integer)` |  |
| `sleep/1` | `sleep(+number)` |  |
| `time/1` | `time(:callable)` |  |
| `unsetenv/1` | `unsetenv(+atom)` |  |
| `wall_time/1` | `wall_time(-integer)` |  |

</details>

### POSIX time

<details markdown="1">
<summary>22 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `pid/1` | `pid(-integer)` |  |
| `posix_chmod/2` | `posix_chmod(+atom,+integer)` |  |
| `posix_ctime/2` | `posix_ctime(+integer,-atom)` |  |
| `posix_file_mode/2` | `posix_file_mode(+atom,-integer)` |  |
| `posix_file_times/4` | `posix_file_times(+atom,-float,-float,-float)` |  |
| `posix_file_type/2` | `posix_file_type(+atom,-atom)` |  |
| `posix_fork/1` | `posix_fork(-integer)` |  |
| `posix_getpid/1` | `posix_getpid(-integer)` |  |
| `posix_getppid/1` | `posix_getppid(-integer)` |  |
| `posix_gmtime/2` | `posix_gmtime(+integer,-compound)` |  |
| `posix_link/2` | `posix_link(+atom,+atom)` |  |
| `posix_localtime/2` | `posix_localtime(+integer,-compound)` |  |
| `posix_mktime/2` | `posix_mktime(+compound,-integer)` |  |
| `posix_readlink/2` | `posix_readlink(+atom,-atom)` |  |
| `posix_realpath/2` | `posix_realpath(+atom,-atom)` |  |
| `posix_rmdir/1` | `posix_rmdir(+atom)` |  |
| `posix_set_file_times/3` | `posix_set_file_times(+atom,+number,+number)` |  |
| `posix_strftime/3` | `posix_strftime(+atom,-atom,+compound)` |  |
| `posix_strptime/3` | `posix_strptime(+atom,+atom,-compound)` |  |
| `posix_symlink/2` | `posix_symlink(+atom,+atom)` |  |
| `posix_time/1` | `posix_time(-integer)` |  |
| `posix_unlink/1` | `posix_unlink(+atom)` |  |

</details>

### Regular expressions

<details markdown="1">
<summary>5 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `sre_compile/2` | `sre_compile(+string,-string,)` |  |
| `sre_match/4` | `sre_match(+string,+string,-string,-string,)` |  |
| `sre_matchp/4` | `sre_matchp(+string,+string,-string,-string,)` |  |
| `sre_subst/4` | `sre_subst(+string,+string,-string,-string,)` |  |
| `sre_substp/4` | `sre_substp(+string,+string,-string,-string,)` |  |

</details>

### CSV

<details markdown="1">
<summary>4 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `parse_csv_file/2` | `parse_csv_file(+atom,+list)` |  |
| `parse_csv_line/2` | `parse_csv_line(+atom,-list)` |  |
| `parse_csv_line/3` | `parse_csv_line(+atom,-compound,+options)` |  |
| `write_csv_file/3` | `write_csv_file(+atom,+list,+options)` |  |

</details>

### Foreign function interface

<details markdown="1">
<summary>5 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `foreign_callback/4` | `foreign_callback(:callable,+list,+atom,-integer)` |  |
| `foreign_callback_free/1` | `foreign_callback_free(+integer)` |  |
| `foreign_handle/2` | `foreign_handle(@term,?atom)` |  |
| `foreign_struct/2` | `foreign_struct(+atom,+list)` |  |
| `use_foreign_module/2` | `use_foreign_module(+atom,+list)` |  |

</details>

### library(actors)

<details markdown="1">
<summary>30 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `actor_alive/1` | `actor_alive(+integer)` |  |
| `actor_call/3` | `actor_call(+integer,+term,?term)` |  |
| `actor_call/4` | `actor_call(+integer,+term,?term,+number)` |  |
| `actor_cancel_timer/1` | `actor_cancel_timer(+integer)` |  |
| `actor_demonitor/1` | `actor_demonitor(+term)` |  |
| `actor_demonitor/2` | `actor_demonitor(+term,+list)` |  |
| `actor_exit/2` | `actor_exit(+integer,+term)` |  |
| `actor_flag/2` | `actor_flag(+atom,?boolean)` |  |
| `actor_link/1` | `actor_link(+integer)` |  |
| `actor_monitor/2` | `actor_monitor(+integer,-term)` |  |
| `actor_property/2` | `actor_property(+integer,?term)` |  |
| `actor_recv/1` | `actor_recv(?term)` |  |
| `actor_recv/2` | `actor_recv(?term,+list)` |  |
| `actor_register/2` | `actor_register(+atom,+integer)` |  |
| `actor_reply/2` | `actor_reply(+term,+term)` |  |
| `actor_self/1` | `actor_self(-integer)` |  |
| `actor_send/2` | `actor_send(+integer,+term)` |  |
| `actor_send_after/4` | `actor_send_after(+number,+integer,+term,-integer)` |  |
| `actor_spawn/2` | `actor_spawn(+callable,-integer)` |  |
| `actor_spawn/3` | `actor_spawn(+callable,-integer,+list)` |  |
| `actor_unlink/1` | `actor_unlink(+integer)` |  |
| `actor_unregister/1` | `actor_unregister(+atom)` |  |
| `actor_whereis/2` | `actor_whereis(+atom,-integer)` |  |
| `supervisor/2` | `supervisor(+list,+list)` |  |
| `supervisor_children/2` | `supervisor_children(+integer,-list)` |  |
| `supervisor_start/2` | `supervisor_start(+list,-integer)` |  |
| `supervisor_start/3` | `supervisor_start(+list,-integer,+list)` |  |
| `supervisor_start_child/3` | `supervisor_start_child(+integer,+callable,-integer)` |  |
| `supervisor_stop/1` | `supervisor_stop(+integer)` |  |
| `supervisor_terminate_child/2` | `supervisor_terminate_child(+integer,+integer)` |  |

</details>

### library(arithmetic)

<details markdown="1">
<summary>5 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `lsb/2` | `lsb(+integer,?integer)` |  |
| `msb/2` | `msb(+integer,?integer)` |  |
| `number_to_rational/2` | `number_to_rational(+number,-rational)` |  |
| `popcount/2` | `popcount(+integer,?integer)` |  |
| `rational_numerator_denominator/3` | `rational_numerator_denominator(+rational,-integer,-integer)` |  |

</details>

### library(builtins)

<details markdown="1">
<summary>90 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `absolute_filename/2` | `absolute_filename(+atom,?atom)` |  |
| `append/1` | `append(+filename)` |  |
| `argv/1` | `argv(-list)` |  |
| `assert/1` | `assert(+term)` |  |
| `atom_number/2` | `atom_number(?atom,?number)` |  |
| `atom_string/2` | `atom_string(?atomic,?term)` |  |
| `atom_to_term/3` | `atom_to_term(+atomic,-term,-list)` |  |
| `b_getval/2` | `b_getval(+atom,?term)` |  |
| `b_setval/2` | `b_setval(+atom,+term)` |  |
| `bagof/3` | `bagof(+term,:callable,?list)` | ISO |
| `call_residue_vars/2` | `call_residue_vars(@goal,-list)` |  |
| `call_with_inference_limit/3` | `call_with_inference_limit(:callable,+integer,-term)` |  |
| `chars_base64/3` | `chars_base64(+atom,?atom,+list)` |  |
| `chars_urlenc/3` | `chars_urlenc(+atom,?atom,+list)` |  |
| `compound_name_arguments/3` | `compound_name_arguments(?compound,?atomic,?list)` |  |
| `compound_name_arity/3` | `compound_name_arity(?compound,?atomic,?integer)` |  |
| `concat_atom/2` | `concat_atom(+list,?atom)` |  |
| `concat_atom/3` | `concat_atom(?list,+atomic,?atom)` |  |
| `current_key/1` | `current_key(?term)` |  |
| `current_op/3` | `current_op(?integer,?atom,?atom)` | ISO |
| `current_prolog_flag/2` | `current_prolog_flag(+callable,+term)` | ISO |
| `deconsult/1` | `deconsult(+list)` |  |
| `destroy_module/1` | `destroy_module(+atom)` |  |
| `downcase_atom/2` | `downcase_atom(+term,?term)` |  |
| `engine_create/3` | `engine_create(+term,+callable,?stream)` |  |
| `engine_create/4` | `engine_create(+term,+callable,?stream,+list)` |  |
| `evaluable_property/2` | `evaluable_property(+callable,+term)` | ISO |
| `flag/3` | `flag(+term,?term,+term)` |  |
| `flatten/2` | `flatten(?list,?list)` |  |
| `get0/1` | `get0(?integer)` |  |
| `get0/1` | `get0(+term)` |  |
| `get0/2` | `get0(+stream,?integer)` |  |
| `get0/2` | `get0(+stream,+term)` |  |
| `halt/0` | `halt` | ISO |
| `halt/1` | `halt(+integer)` | ISO |
| `in_temporary_module/3` | `in_temporary_module(?atom,:callable,:callable)` |  |
| `instance/2` | `instance(+term,?term)` |  |
| `length/2` | `length(?term,?integer)` |  |
| `load_files/1` | `load_files(+list)` |  |
| `load_private_key/3` | `load_private_key(+stream,+atom,-term)` |  |
| `load_public_key/2` | `load_public_key(+stream,-term)` |  |
| `name/2` | `name(?atomic,?list)` |  |
| `nb_current/2` | `nb_current(?atom,?term)` |  |
| `nb_delete/1` | `nb_delete(+atom)` |  |
| `nb_getval/2` | `nb_getval(+atom,?term)` |  |
| `nb_setval/2` | `nb_setval(+atom,+term)` |  |
| `number_string/2` | `number_string(?number,?string)` |  |
| `numbervars/3` | `numbervars(+term,+integer,?integer)` |  |
| `open/3` | `open(+atom,+atom,--stream)` | ISO |
| `predicate_property/2` | `predicate_property(+callable,+term)` | ISO |
| `pretty/1` | `pretty(+predicateindicator)` |  |
| `print/1` | `print(+term)` |  |
| `print/2` | `print(+stream,+term)` |  |
| `print_message/2` | `print_message(+atom,+term)` |  |
| `process_wait/2` | `process_wait(+integer,-term)` |  |
| `process_wait/3` | `process_wait(+integer,-term,?list)` |  |
| `put/1` | `put(+integer)` |  |
| `put/2` | `put(+stream,+integer)` |  |
| `rational/3` | `rational(+term,-integer,-integer)` |  |
| `raw_argv/1` | `raw_argv(-list)` |  |
| `read_from_atom/2` | `read_from_atom(+atom,?term)` |  |
| `read_from_chars/2` | `read_from_chars(+chars,?term)` |  |
| `reconsult/1` | `reconsult(+list)` |  |
| `recorda/2` | `recorda(+term,?term)` |  |
| `recorda/3` | `recorda(+term,?term,-term)` |  |
| `recorded/2` | `recorded(?term,?term)` |  |
| `recorded/3` | `recorded(?term,?term,?term)` |  |
| `recordz/2` | `recordz(+term,?term)` |  |
| `recordz/3` | `recordz(+term,?term,-term)` |  |
| `see/1` | `see(+filename)` |  |
| `setof/3` | `setof(+term,+callable,?list)` | ISO |
| `sre_match_all/3` | `sre_match_all(+pattern,+text,-list)` |  |
| `sre_match_all_in_file/3` | `sre_match_all_in_file(+pattern,+filename,-list)` |  |
| `sre_match_all_pos/3` | `sre_match_all_pos(+pattern,+subst,-list)` |  |
| `sre_match_all_pos_in_file/3` | `sre_match_all_pos_in_file(+pattern,+filename,-list)` |  |
| `sre_subst_all/4` | `sre_subst_all(+pattern,+text,+subst,-text)` |  |
| `sre_subst_all_in_file/4` | `sre_subst_all_in_file(+pattern,+filename,+subst,-list)` |  |
| `string_chars/2` | `string_chars(?string,?list)` |  |
| `string_code/3` | `string_code(?integer,+string,?integer)` |  |
| `string_to_atom/2` | `string_to_atom(?string,?atom)` |  |
| `tell/1` | `tell(+filename)` |  |
| `term_hash/3` | `term_hash(+term,+list,-integer)` |  |
| `term_string/2` | `term_string(?term,?string)` |  |
| `term_string/3` | `term_string(?term,?string,+list)` |  |
| `term_to_atom/2` | `term_to_atom(?term,?atom)` |  |
| `term_variables/3` | `term_variables(+term,-list,?tail)` |  |
| `thread_join/2` | `thread_join(+thread,-term)` |  |
| `upcase_atom/2` | `upcase_atom(+term,?term)` |  |
| `writeln/1` | `writeln(+term)` |  |
| `writeln/2` | `writeln(+stream,+term)` |  |

</details>

### library(concurrent)

<details markdown="1">
<summary>4 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `await/2` | `await(+term,?term)` |  |
| `future/3` | `future(+term,+callable,?list)` |  |
| `future_all/2` | `future_all(+list,-term)` |  |
| `future_any/2` | `future_any(+list,-term)` |  |

</details>

### library(freeze)

<details markdown="1">
<summary>3 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `freeze/2` | `freeze(-var,+goal)` |  |
| `frozen/2` | `frozen(@term,-goal)` |  |
| `list_to_conjunction/2` | `list_to_conjunction(?list,?list)` |  |

</details>

### library(gen_server)

<details markdown="1">
<summary>9 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `gen_server/2` | `gen_server(+callable,+term)` |  |
| `gen_server_call/3` | `gen_server_call(+integer,+term,?term)` |  |
| `gen_server_call/4` | `gen_server_call(+integer,+term,?term,+number)` |  |
| `gen_server_cast/2` | `gen_server_cast(+integer,+term)` |  |
| `gen_server_reply/2` | `gen_server_reply(+term,+term)` |  |
| `gen_server_start/3` | `gen_server_start(+callable,+term,-integer)` |  |
| `gen_server_start/4` | `gen_server_start(+callable,+term,-integer,+list)` |  |
| `gen_server_stop/1` | `gen_server_stop(+integer)` |  |
| `gen_server_stop/3` | `gen_server_stop(+integer,+term,+number)` |  |

</details>

### library(gen_statem)

<details markdown="1">
<summary>9 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `gen_statem/2` | `gen_statem(+callable,+term)` |  |
| `gen_statem_call/3` | `gen_statem_call(+integer,+term,?term)` |  |
| `gen_statem_call/4` | `gen_statem_call(+integer,+term,?term,+number)` |  |
| `gen_statem_cast/2` | `gen_statem_cast(+integer,+term)` |  |
| `gen_statem_reply/2` | `gen_statem_reply(+term,+term)` |  |
| `gen_statem_start/3` | `gen_statem_start(+callable,+term,-integer)` |  |
| `gen_statem_start/4` | `gen_statem_start(+callable,+term,-integer,+list)` |  |
| `gen_statem_stop/1` | `gen_statem_stop(+integer)` |  |
| `gen_statem_stop/3` | `gen_statem_stop(+integer,+term,+number)` |  |

</details>

### library(iso_ext)

<details markdown="1">
<summary>14 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `call_cleanup/2` | `call_cleanup(:callable,:callable)` |  |
| `call_det/2` | `call_det(:callable,?boolean)` |  |
| `call_with_time_limit/2` | `call_with_time_limit(+number,:callable)` |  |
| `cfor/3` | `cfor(+evaluable,+evaluable,-var)` |  |
| `countall/2` | `countall(:callable,?integer)` | ISO |
| `expand_goal/2` | `expand_goal(+callable,-callable)` |  |
| `findall/4` | `findall(+term,:callable,-list,+list)` |  |
| `setup_call_cleanup/3` | `setup_call_cleanup(:callable,:callable,:callable)` |  |
| `sig_atomic/1` | `sig_atomic(:callable)` |  |
| `subsumes_term/2` | `subsumes_term(+term,+term)` | ISO |
| `succ/2` | `succ(?integer,+integer)` |  |
| `succ/2` | `succ(+integer,-integer)` |  |
| `time_out/3` | `time_out(:callable,+integer,?atom)` |  |
| `variant/2` | `variant(+term,+term)` |  |

</details>

### library(lists)

<details markdown="1">
<summary>46 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `append/2` | `append(?list,?list)` |  |
| `append/3` | `append(?term,?term,?term)` |  |
| `exclude/2` | `exclude(:callable,?list)` |  |
| `foldl/4` | `foldl(:callable,+list,+var,-var)` |  |
| `foldl/5` | `foldl(:callable,+list,+list,+var,-var)` |  |
| `foldl/6` | `foldl(:callable,+list,+list,+list,+var,-var)` |  |
| `include/2` | `include(:callable,?list)` |  |
| `intersection/3` | `intersection(+list,+list,-list)` |  |
| `is_set/1` | `is_set(+list)` |  |
| `last/2` | `last(+list,-term)` |  |
| `list_max/2` | `list_max(+list,?integer)` |  |
| `list_min/2` | `list_min(+list,?integer)` |  |
| `list_sum/2` | `list_sum(+list,?integer)` |  |
| `maplist/2` | `maplist(:callable,+list)` |  |
| `maplist/3` | `maplist(:callable,+list,+list)` |  |
| `maplist/4` | `maplist(:callable,+list,+list,+list)` |  |
| `maplist/5` | `maplist(:callable,+list,+list,+list,+list)` |  |
| `maplist/6` | `maplist(:callable,+list,+list,+list,+list,+list)` |  |
| `maplist/7` | `maplist(:callable,+list,+list,+list,+list,+list,+list)` |  |
| `maplist/8` | `maplist(:callable,+list,+list,+list,+list,+list,+list,+list)` |  |
| `max_list/2` | `max_list(+list,?integer)` |  |
| `member/2` | `member(?term,?term)` |  |
| `memberchk/2` | `memberchk(?term,?term)` |  |
| `min_list/2` | `min_list(+list,?integer)` |  |
| `nth0/3` | `nth0(?integer,?term,?term)` |  |
| `nth0/4` | `nth0(?integer,?term,?term,?term)` |  |
| `nth1/3` | `nth1(?integer,?term,?term)` |  |
| `nth1/4` | `nth1(?integer,+term,?term,?term)` |  |
| `permutation/2` | `permutation(?list,?list)` |  |
| `reverse/2` | `reverse(?list,?list)` |  |
| `same_length/2` | `same_length(?list,?list)` |  |
| `select/3` | `select(+term,+term,?term)` |  |
| `select/4` | `select(?term,?list,?term,?list)` |  |
| `selectchk/3` | `selectchk(+term,?term,?term)` |  |
| `selectchk/4` | `selectchk(?term,?list,?term,?list)` |  |
| `subtract/3` | `subtract(+list,+list,-list)` |  |
| `sum_list/2` | `sum_list(+list,?integer)` |  |
| `tasklist/2` | `tasklist(:callable,+list)` |  |
| `tasklist/3` | `tasklist(:callable,+list,+list)` |  |
| `tasklist/4` | `tasklist(:callable,+list,+list,+list)` |  |
| `tasklist/5` | `tasklist(:callable,+list,+list,+list,+list)` |  |
| `tasklist/6` | `tasklist(:callable,+list,+list,+list,+list,+list)` |  |
| `tasklist/7` | `tasklist(:callable,+list,+list,+list,+list,+list,+list)` |  |
| `tasklist/8` | `tasklist(:callable,+list,+list,+list,+list,+list,+list,+list)` |  |
| `transpose/2` | `transpose(?list,?list)` |  |
| `union/3` | `union(+list,+list,-list)` |  |

</details>

### library(sandbox)

<details markdown="1">
<summary>6 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `safe_call/1` | `safe_call(:callable)` |  |
| `safe_call/2` | `safe_call(:callable,?term)` |  |
| `safe_goal/1` | `safe_goal(:callable)` |  |
| `safe_guard/2` | `safe_guard(:callable,-callable)` |  |
| `safe_load/2` | `safe_load(+atom,+term)` |  |
| `safe_load/3` | `safe_load(+atom,+term,+list)` |  |

</details>

### library(sqlite3)

<details markdown="1">
<summary>15 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `sqlite3_close/2` | `sqlite3_close(+stream,-integer)` |  |
| `sqlite3_column_count/2` | `sqlite3_column_count(+stream,-integer)` |  |
| `sqlite3_column_double/3` | `sqlite3_column_double(+stream,+integer,-float)` |  |
| `sqlite3_column_int64/3` | `sqlite3_column_int64(+stream,+integer,-integer)` |  |
| `sqlite3_column_name/3` | `sqlite3_column_name(+stream,+integer,-atom)` |  |
| `sqlite3_column_text/3` | `sqlite3_column_text(+stream,+integer,-string)` |  |
| `sqlite3_column_type/3` | `sqlite3_column_type(+stream,+integer,-integer)` |  |
| `sqlite3_exec/3` | `sqlite3_exec(+stream,+atom,:callable)` |  |
| `sqlite3_exec/6` | `sqlite3_exec(+stream,+atom,+integer,+integer,-integer,-integer)` |  |
| `sqlite3_finalize/2` | `sqlite3_finalize(+stream,-integer)` |  |
| `sqlite3_open/3` | `sqlite3_open(+atom,--stream,-integer)` |  |
| `sqlite3_prepare_v2/6` | `sqlite3_prepare_v2(+stream,+atom,+integer,-integer,-integer,-integer)` |  |
| `sqlite3_query/4` | `sqlite3_query(+stream,+string,-list,-list)` |  |
| `sqlite3_step/2` | `sqlite3_step(+stream,-integer)` |  |
| `sqlite_flag/2` | `sqlite_flag(+atom,-integer)` |  |

</details>

### library(tty)

<details markdown="1">
<summary>8 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `menu/3` | `menu(+term,+list,-term)` |  |
| `tty_action/1` | `tty_action(+term)` |  |
| `tty_clear/0` | `tty_clear` |  |
| `tty_flash/0` | `tty_flash` |  |
| `tty_goto/2` | `tty_goto(+integer,+integer)` |  |
| `tty_nl/1` | `tty_nl(+integer)` |  |
| `tty_size/2` | `tty_size(-integer,-integer)` |  |
| `ttyflush/0` | `ttyflush` |  |

</details>

### Other

<details markdown="1">
<summary>10 predicates</summary>

| Predicate | Template | |
|---|---|---|
| `/\/2` | `/\(+integer,+integer,-integer)` | ISO evaluable |
| `=@=/2` | `=@=(+term,+term)` |  |
| `=\=/2` | `=\=(+number,+number)` | ISO |
| `?=/2` | `?=(+term,+term)` |  |
| `\//2` | `\/(+integer,+integer,-integer)` | ISO evaluable |
| `\/1` | `\(+integer,-integer)` | ISO evaluable |
| `\+/1` | `\+(:callable)` | ISO |
| `\=/2` | `\=(+term,+term)` | ISO |
| `\==/2` | `\==(+term,+term)` | ISO |
| `\=@=/2` | `\=@=(+term,+term)` |  |

</details>

<!-- END GENERATED PREDICATE REFERENCE -->


Blackboard functions
====================

The blackboard is global in scope and shared among threads. The
following are *SICStus Prolog* & *SWI-Prolog* (if `expects_dialect(sicstus)`)
compatible:

	bb_put/2					# bb_put(:atom, +term)
	bb_get/2					# bb_get(:atom, ?term)
	bb_update/3					# bb_update(:atom, ?term, ?term)
	bb_delete/2					# bb_delete(:atom, ?term)

The following is undone on backtracking and is a *Scryer Prolog*
extension:

	bb_b_put/2					# bb_b_put(:atom, +term)

For state a computation keeps to itself, the *SWI-Prolog* global
variables are each thread's, engine's and task's own, starting with none,
and *b_setval/2* is undone on backtracking:

	b_setval/2					# b_setval(+atom, +term)
	b_getval/2					# b_getval(+atom, ?term)
	nb_setval/2					# nb_setval(+atom, +term)
	nb_getval/2					# nb_getval(+atom, ?term)
	nb_current/2				# nb_current(?atom, ?term)
	nb_delete/1					# nb_delete(+atom)

A *SWI-Prolog* compatible global counter, atomic across threads:

	flag/3						# flag(+key, ?old, +new)

The key is an atom, an integer or a compound (by name/arity), a flag
never set is 0, and *new* is stored as is if an atom, else evaluated.

Note: attributes are preserved across bb_put/bb_get like Scryer
and SWI Prologs. But note: *bb_put/2* ensures copies of attributed
variables, *bb_b_put/2* ensures live references:
```console
	✗ tpl -q
	?- freeze(V1,writeln(hello(V1))), bb_put(key,V1), bb_get(key,V2), V1=99, V2=98.
	hello(99)
	hello(98)
	   V1 = 99, V2 = 98.
	?- freeze(V1,writeln(hello(V1))), bb_b_put(key,V1), bb_get(key,V2), V2=99.
	hello(99)
	   V1 = 99, V2 = 99.
	?-
```


Crypto functions
================

These follow SWI's library(crypto), where the TLS library has what
they need; an algorithm or cipher it lacks is a domain error. mbed TLS
has neither BLAKE2, SHA-512/256 nor Ed25519, and wolfSSL no Ed25519,
X25519 or RIPEMD-160 through its OpenSSL layer, nor GCM IVs under 8
bytes. As in SWI, Ed25519, X25519, the named curves and
*crypto_file_hash/3* need `use_module(library(crypto))`; the rest are builtins. They are only
available when compiled with TLS, except the named curves, which are
Prolog.

As an error may well be logged, one over a private or secret key, a
password or a scalar names it, as *domain_error(cipher_key_length, key)*
or *domain_error(private_key, ec)*, where SWI's may hold the secret
itself.

Hash data to a hexadecimal string representing the cryptographic
strength hashed value. Data is an atom, a string, or a list of codes
or chars. The options are *algorithm(Name)* where *Name* can be
*sha1*, *sha224*, *sha256* (the default), *sha384*, *sha512*,
*sha512_256*, *sha3_224*, *sha3_256*, *sha3_384*, *sha3_512*,
*blake2s256*, *blake2b512*, *md5* or *ripemd160*, *encoding(utf8)* (the
default) or *encoding(octet)* to hash each code as one byte, and
optionally *hmac(Key)* where *Key* is an atom or string (taken as
UTF-8), a list of byte values, or a list of chars...

	crypto_data_hash/3          # crypto_data_hash(+data,-hash,+options)

Data can also be hashed in pieces, with the same options. A context holds
the hash so far and is never changed: *crypto_data_context/3* gives a new
one with *Data* added, so two can go on from one. *crypto_file_hash/3*,
from library(crypto), hashes a file without holding it in memory. It
hashes the file's bytes, whatever *encoding* says; SWI's needs
*encoding(octet)* to do so if any is over 127...

	crypto_context_new/2        # crypto_context_new(-context,+options)
	crypto_data_context/3       # crypto_data_context(+data,+context,-context)
	crypto_context_hash/2       # crypto_context_hash(+context,-hash)
	crypto_file_hash/3          # crypto_file_hash(+file,-hash,+options)

A hash stream reads from or writes to another stream, a file or a socket
say, and hashes the bytes that go through it. *crypto_stream_hash/2*
gives the hash so far. Closing it leaves the other stream open, to go on
with, unless given the option *close_parent(true)*. (SWI's manual has
that as the default, but its default is *false* too.) Closing the other
stream closes both...

	crypto_open_hash_stream/3   # crypto_open_hash_stream(+stream,-stream,+options)
	crypto_stream_hash/2        # crypto_stream_hash(+stream,-hash)

*crypto_data_hkdf/4* derives *Length* bytes of key material from
*Data* by HKDF (RFC 5869), as a list of bytes. The options are
*algorithm(Name)*, any digest above (*sha256* by default), *salt(Bytes)*
and *info(Text)*, each taken one byte per code, and *encoding(utf8)* or
*encoding(octet)* for *Data*. At most 255 digests' worth can be
derived...

	crypto_data_hkdf/4          # crypto_data_hkdf(+data,+length,-bytes,+options)

*crypto_password_hash/3* hashes a password by PBKDF2 with HMAC-SHA512,
giving an atom such as '$pbkdf2-sha512$t=131072$Salt$Hash' that holds
its parameters, as SWI writes it. The options are *cost(C)* for 2^C
iterations (17 by default, at most 24), *salt(Bytes)* (16 random bytes
by default) and *algorithm(pbkdf2-sha512)*, the only one: SWI's bcrypt
isn't here. *crypto_password_hash/2* does the same with no options when
*Hash* is unbound, and otherwise succeeds if *Hash* is *Password*'s,
failing for a hash in a format it doesn't know...

	crypto_password_hash/2      # crypto_password_hash(+password,?hash)
	crypto_password_hash/3      # crypto_password_hash(+password,-hash,+options)

*crypto_data_encrypt/6* and *crypto_data_decrypt/6* encrypt and decrypt
with a cipher named as OpenSSL names it, such as *aes-128-gcm*,
*aes-256-cbc*, *aes-256-ctr* or *chacha20-poly1305*; mbed TLS has the
AES ECB, CBC, CTR and GCM ciphers and ChaCha20-Poly1305. *Key* and *IV*
are lists of bytes, or atoms or strings taken one byte per code. The
cipher text is a string of such codes. The options are
*encoding(utf8)* (the default) or *encoding(octet)* for the plain text,
*padding(block)* (the default) or *padding(none)*, and *aad(Data)* for
data an authenticating cipher (GCM, ChaCha20-Poly1305) checks along
with the text, as Scryer has it. Such a cipher needs *tag(Tag)*:
encrypting, it gives *tag_length(L)* bytes (16 by default); decrypting,
it takes the tag, at least *min_tag_length(L)* bytes long (16 by
default). mbed TLS takes only 16-byte ChaCha20-Poly1305 tags. A failed
decryption, a wrong key or tag, raises SWI's
*error(ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed'), _)*...

	crypto_data_encrypt/6       # crypto_data_encrypt(+plain,+cipher,+key,+iv,-text,+options)
	crypto_data_decrypt/6       # crypto_data_decrypt(+text,+cipher,+key,+iv,-plain,+options)

Ed25519 (RFC 8032) and X25519 (RFC 7748), from library(crypto). A key
pair is an atom of hex, the PKCS#8 key with its public key that SWI
gives, made from a 32-byte seed, or from random bytes; a public key is
the hex of its 32 bytes. *load_private_key/3* and *load_public_key/2*
read Ed25519 keys as *private_key(ed25519(Hex))* and
*public_key(ed25519(Hex))*, which these take too. Keys, seeds and
signatures may be given as hex or as lists of bytes. Signing and
verifying take *encoding(Enc)* for *Data*: *utf8* (the default),
*octet*, *text* or *hex*. *curve25519_scalar_mult/3* multiplies a point
by a scalar, an integer (taken as 32 bytes little-endian) or 32 bytes,
for Diffie-Hellman from *curve25519_generator/1*, and fails for a point
of small order...

	ed25519_new_keypair/1       # ed25519_new_keypair(-keypair)
	ed25519_seed_keypair/2      # ed25519_seed_keypair(+seed,-keypair)
	ed25519_keypair_public_key/2 # ed25519_keypair_public_key(+keypair,-key)
	ed25519_sign/4              # ed25519_sign(+keypair,+data,-signature,+options)
	ed25519_verify/4            # ed25519_verify(+key,+data,+signature,+options)
	curve25519_generator/1      # curve25519_generator(-point)
	curve25519_scalar_mult/3    # curve25519_scalar_mult(+scalar,+point,-point)

Named elliptic curves over prime fields, in library(crypto) and in
Prolog, so in every build: *prime192v1*, *secp224r1*, *prime256v1*,
*secp384r1*, *secp521r1* and *secp256k1*. Points are *point(X, Y)*.
*crypto_curve_scalar_mult/4* multiplies a point on the curve by an
integer, raising *domain_error(point_on_curve, Point)* for one that
isn't and *domain_error(finite_point, Scalar)* where the product is the
point at infinity. It isn't constant-time, so it can leak a secret
scalar through timing, unlike OpenSSL's in SWI. The evaluable
*powm(B, E, M)*, B^E mod M as in SWI, gives modular inverses in these
fields as *powm(X, P-2, P)*...

	crypto_name_curve/2         # crypto_name_curve(+name,-curve)
	crypto_curve_order/2        # crypto_curve_order(+curve,-integer)
	crypto_curve_generator/2    # crypto_curve_generator(+curve,-point)
	crypto_curve_scalar_mult/4  # crypto_curve_scalar_mult(+curve,+scalar,+point,-point)

ECDSA signatures on the prime256v1 (P-256), secp384r1 (P-384) and
secp521r1 (P-521) curves, as in SWI's library(crypto) and library(ssl).
*load_private_key/3* and *load_public_key/2* read a key, PEM or DER,
from a stream, a private one decrypted with *Password* if it is
encrypted ('' if it isn't). An EC key on one of these curves comes back
as *private_key(ec(Private, Public, Curve))* or *public_key(ec(-,
Public, Curve))*, its parts strings of hex; an RSA key as below; an
Ed25519 key as for library(crypto) above, where the TLS library has
them; and any other key as *private_key(Kind)* or *public_key(Kind)*,
*Kind* an atom naming it, such as *dsa_key*, or *ec_key* for another
curve, where SWI loads those in full. *ecdsa_sign/4* signs *Data*, meant to be a hash, giving a DER
signature as a string of hex, and *ecdsa_verify/4* succeeds if
*Signature* is *Data*'s under the public key. The option
*encoding(Enc)* says how *Data* is read: *hex* (the default), *octet*,
or *utf8* and *text*, both as UTF-8. Signing needs only the private
key's scalar. wolfSSL can't sign data that is all zeros, or more than
64 bytes of it on P-521, and refuses the scalar 1. These are only
available when compiled with TLS...

	load_private_key/3          # load_private_key(+stream,+password,-key)
	load_public_key/2           # load_public_key(+stream,-key)
	ecdsa_sign/4                # ecdsa_sign(+key,+data,-signature,+options)
	ecdsa_verify/4              # ecdsa_verify(+key,+data,+signature,+options)

RSA signatures with PKCS#1 v1.5 padding, as in SWI's library(crypto).
*load_private_key/3* gives an RSA key as *private_key(rsa(N, E, D, P, Q,
DP, DQ, QI))*, its parts strings of hex, and *load_public_key/2* as
*public_key(rsa(N, E, -, -, -, -, -, -))*, which can as well be made from
an *N* and *E* had elsewhere, such as from a JSON Web Key. *rsa_sign/4*
signs *Data*, which must be a hash already, giving a string of hex, and
*rsa_verify/4* succeeds if *Signature* is *Data*'s under the public key.
The option *type(Type)* says which hash *Data* is: *sha1*, *sha224*,
*sha256* (the default), *sha384* or *sha512*, and *encoding(Enc)* is as
for ECDSA. Signing *Data* of the wrong length for its type is a domain
error, and verifying it fails. Signing needs all eight parts of the key.
Keys can be up to 16384 bits, but mbed TLS and wolfSSL as usually built
stop at 4096. A key for RSA-PSS, or of more than two primes, can't be
used, and loads as *private_key(rsa_key)*, or not at all.
These are only available when compiled with TLS...

	rsa_sign/4                  # rsa_sign(+key,+data,-signature,+options)
	rsa_verify/4                # rsa_verify(+key,+data,+signature,+options)

RSA encryption with the same keys, also as in SWI's library(crypto).
What *rsa_public_encrypt/4* encrypts, *rsa_private_decrypt/4* decrypts,
and what *rsa_private_encrypt/4* does, *rsa_public_decrypt/4*. The
cipher text is a string of codes below 256, as many as the key has
bytes. The options are *encoding(utf8)* (the default, *text* being the
same) or *encoding(octet)* for the plain text, and *padding(P)*: *pkcs1*
(the default), *pkcs1_oaep* (with SHA-1, and only for the first two) or
*none*. A 2048-bit key takes at most 245 bytes with *pkcs1*, 214 with
*pkcs1_oaep* and exactly 256 with *none*, so what is encrypted is
usually the key of a cipher for *crypto_data_encrypt/6*. Text of the
wrong length, or that doesn't decrypt, raises an *ssl_error/4*, but
OpenSSL from 3.2 on gives random text for a *pkcs1* one encrypted with
another key, so as not to help an attacker: use *pkcs1_oaep* where there
is a choice. mbed TLS can't use a private key with *padding(none)*,
which is a domain error, and wolfSSL can't encrypt or decrypt empty text.
These are only available when compiled with TLS...

	rsa_public_encrypt/4        # rsa_public_encrypt(+key,+plain,-cipher,+options)
	rsa_private_decrypt/4       # rsa_private_decrypt(+key,+cipher,-plain,+options)
	rsa_private_encrypt/4       # rsa_private_encrypt(+key,+plain,-cipher,+options)
	rsa_public_decrypt/4        # rsa_public_decrypt(+key,+cipher,-plain,+options)

SHA-1 is built in, so *sha_hash/3* and *hash_atom/2*, as in SWI's
library(sha), work in every build. *sha_hash/3* gives the digest as a
list of bytes. Data is an atom, a string, or a list of codes or chars.
The options are *algorithm(Name)*, where *Name* is *sha1* (the default)
or, when compiled with TLS, *sha256*, *sha384* or *sha512*, and
*encoding(utf8)* (the default) or *encoding(octet)* to hash each code
as one byte. *hmac_sha/4*, also from SWI's library(sha), gives an HMAC
as a list of bytes. Its key and data take one byte per code, as in SWI,
so a code over 255 is an error. Its algorithm is *sha1* (the default)
or, when compiled with TLS, *sha256*. *hash_atom/2* turns the bytes
into an atom of lowercase hex...

	sha_hash/3                  # sha_hash(+data,-bytes,+options)
	hmac_sha/4                  # hmac_sha(+key,+data,-bytes,+options)
	hash_atom/2                 # hash_atom(+bytes,-atom)

Generate 'N' random bytes.

	crypto_n_random_bytes(N, Bs) # crypto_n_random_bytes(+integer, -codes)

Convert a hexadecimal string to a byte-list. At least one arg must be
instantiated...

	hex_bytes/2                 # hex_bytes(?hash,?bytes)


Parsing CSV with builtins
=========================

Fast, efficient parsing of CSV files.

Reading:

	parse_csv_line/2			# parse_csv_line(+atom,-list)
	parse_csv_line/3			# parse_csv_line(+atom,-compound,+options)
	parse_csv_file/2			# parse_csv_file(+filename,+options)

Where options can be:

	trim(Boolean)				# default false, trims leading and trailing whitespace
	numbers(Boolean)			# default false, converts integers and floats
	header(Boolean)				# default false, skip first (header) line in file
	comments(Boolean)			# default false, skip lines beginning with comment character in file
	comment(Char)				# default '#', set the comment character
	strings(Boolean)			# default depends on type of input (atom or string)
	arity(Integer)				# default to not checking arity, otherwise throw domain_error
	assert(Boolean)				# default false, assertz to database instead (assumed for files, needs a functor)
	functor(Atom)				# default output is a list, create a structure (mandatory for files and with assert)
	quote(Char)					# default to double-quote
	sep(Char)					# default to comma for .csv or unknown files & TAB for .tsv files

Writing:

	write_csv_file/3			# write_csv_file(+filename,+list,+options)

Where options can be:

	append(Boolean)				# default is to truncate file, or append to file
	strings(Boolean)			# default depends on type of input (atom or string)
	sep(Char)					# default to comma for .csv or unknown files & TAB for .tsv files

Examples...

```console
	?- L=[["1 1",12,'1 3'],[],['21','','23']], write_csv_file('x.csv',L,[]).

	$ cat x.csv
	"1 1",12,1 3

	21,,23

	?- Row=["1 1",12,'1 3'], L=[Row], write_csv_file('x.csv',L,[]).

	$ cat x.csv
	"1 1",12,1 3

	?- parse_csv_line('123,2.345,3456789',T).
	   T = ['123','2.345','3456789'].
	?- parse_csv_line("123,2.345,3456789",T).
	   T = ["123","2.345","3456789"].
	?- parse_csv_line('123,2.345,3456789',T,[functor(f)]).
	   T = f('123','2.345','3456789').
	?- parse_csv_line('123,2.345,3456789',T,[functor(f),numbers(true)]).
	   T = f(123,2.345,3456789).
	?- parse_csv_line('abc, abc, a b c ',T).
	   T = [abc,' abc',' a b c '].
	?- parse_csv_line('abc, abc, a b c ',T,[trim(true)]).
	   T = [abc,abc,'a b c'].
	?- parse_csv_line('123,2.345,3456789',T,[functor(f),numbers(true),assert(true)]).
	   true.
	?- f(A,B,C).
	   A = 123, B = 2.345, C = 3456789.
	?- time(parse_csv_file('../logtalk3/library/csv/test_files/tickers.csv',[functor(f),quote('\'')])).
	% Parsed 35193 lines
	% Time elapsed 0.096s, 3 Inferences, 0.000 MLips)
		  true.
	?- f(A,B,C,D,E,F).
	   A = '1125:HK', B = 'OTCGREY', C = 'Stock', D = 'USD', E = '1999-06-22', F = '2019-10-22'
	;  A = '6317:TK', B = 'PINK', C = 'Stock', D = 'USD', E = '2018-06-27', F = '2020-03-02'
	;  A = 'A', B = 'NYSE', C = 'Stock', D = 'USD', E = '1999-11-18', F = '2021-06-25'
	;  A = 'AA', B = 'NYSE', C = 'Stock', D = 'USD', E = '2016-11-01', F = '2021-06-25'
	;  A = 'AA-W', B = 'NYSE', C = 'Stock', D = 'USD', E = '2016-10-18', F = '2016-11-08'
	;  A = 'AAA', B = 'NYSEARCA', C = 'ETF', D = 'USD', E = '2020-09-09', F = '2021-06-25'
	;
```


HTTP 1.1
========

After SWI-Prolog's libraries of the same names. Text comes back as
strings, not atoms, unless asked for with *to(atom)*. *http_open/3*
reads the body as it arrives, a chunked one too, where bad framing
raises *io_error(read, S)*. The server serves one
request at a time, unless a handler moves it to a thread of its own,
and returns only when stopped. A connection whose
TLS handshake takes longer than *timeout(Secs)*, 60 seconds unless given
(or *infinite*), or which then sends nothing for as long, is closed, so
it can't hold up the requests behind it. With threads, each connection's
handshake and request head are read on a thread of its own, within that
time as a whole, so a quiet client holds up none; at most 16 connections
from one address, and 256 in all, wait at once. A failed TLS handshake, such as
plain HTTP sent to HTTPS, drops that client and the server goes on, as
it does half a second after running out of streams or file descriptors.
On the client side *timeout(Secs)* bounds connecting and the TLS
handshake too, raising *socket_error(etimedout, Addr)*, and a time limit,
an interrupt or *thread_cancel/1* reaches a connect as it does a read.
For a URL from an untrusted party, *address_filter(Filter)* makes
*http_open/3* connect only to an address *call(Filter, Host, IP)*
allows, at every hop, as *tcp_connect/3* does; *ip_class/2* in
library(socket) says which addresses are public.

	:- use_module(library(http/http_open)).
	:- use_module(library(http/http_client)).
	:- use_module(library(http/thread_httpd)).
	:- use_module(library(http/http_dispatch)).
	:- use_module(library(http/http_server)).	# the server and dispatch in one
	:- use_module(library(http)).				# all of the above

	http_open/3				# http_open(+Url, -Stream, +Opts)
	http_get/3				# http_get(+Url, -Data, +Opts)
	http_post/4				# http_post(+Url, +Data, -Reply, +Opts)
	http_put/4				# http_put(+Url, +Data, -Reply, +Opts)
	http_patch/4			# http_patch(+Url, +Data, -Reply, +Opts)
	http_delete/3			# http_delete(+Url, -Data, +Opts)
	http_read_data/3		# http_read_data(+Request, -Data, +Opts)
	http_server/2			# http_server(:Goal, +Opts)
	http_stop_server/2		# http_stop_server(+Port, +Opts)
	http_handler/3			# http_handler(+Path, :Closure, +Opts)
	http_dispatch/1			# http_dispatch(+Request)
	http_redirect/3			# http_redirect(+How, +To, +Request)
	http_404/2				# http_404(+Opts, +Request)
	http_switch_protocol/2	# http_switch_protocol(:Goal, +Opts)
	http_spawn/2			# http_spawn(:Goal, +Opts)
	http_stream_reply/2		# http_stream_reply(:Goal, +Opts)

```console
	?- http_get("https://github.com/trealla-prolog/trealla", Data, [status_code(Code)]).
	   Data = "\n\n\n\n\n\n<!DOCTYPE html>\n<html\n"||... , Code = 200.
```

A handler writes a CGI-style reply to current output: header lines, a
blank line, then the body. One that fails or throws is answered with a
500, and what it threw is printed on the server's *user_error*, not
sent; throwing `http_reply(server_error(Why))` sends Why.

```prolog
	:- use_module(library(http/http_server)).
	:- http_handler(root(hello), say_hi, []).

	say_hi(_Request) :-
		format("Content-type: text/plain~n~n"),
		format("Hello World!~n").

	main :- http_server(http_dispatch, [port(8080)]).
```

A handler can instead take the connection over, to go on in another
protocol such as WebSocket on the same port. *http_switch_protocol/2*
replies 101 Switching Protocols, with any *headers([Name(Value), ...])*
given and no *Content-Length* or *Connection: close*, then calls
*call(Goal, In, Out)* on the raw connection, with no timeout. In and
Out are the one socket stream, to close once. If Goal succeeds the
connection is its own, to keep or pass to a thread; if it fails or
throws, the server closes it. As the server takes one request at a
time, a long-lived protocol belongs in a thread Goal creates.

A handler that waits, on a model or a long computation, can move the
rest of its request to a thread of its own with *http_spawn/2*, as in
SWI-Prolog, or with the handler option *spawn([])*, and the server
goes back to accepting at once. Goal's output is the reply, as a
handler's is. The server's *max_spawned(N)* option, 100 unless given
(or *infinite*), caps such requests; one more gets 503 Service
Unavailable, and up to 1 MB of its body is read and dropped, for 5
seconds at most, so a client still sending sees the 503 rather than a
reset. The option *pool(Pool)* counts a request among Pool's, any
ground term, each pool having *max_spawned(N)* of its own, so one kind
of request can't shut out another. Without threads, Goal runs in place.

*http_stream_reply/2* replies 200 at once, with any *headers([...])*
given, *Connection: close* and no *Content-Length*, then calls
*call(Goal, Out)* on the connection: what Goal writes reaches the client
as it is flushed, and the body ends when the connection closes after
Goal. A client hanging up ends Goal quietly.

```prolog
	:- http_handler(root(events), events, [spawn([])]).

	events(_Request) :-
		http_stream_reply(emit, [headers([content_type('text/event-stream'), cache_control('no-cache')])]).

	emit(Out) :-
		between(1, 3, I),
			format(Out, "data: ~d~n~n", [I]),
			flush_output(Out),
			sleep(1),
		fail.
	emit(_).
```


WebSockets
==========

After SWI-Prolog's *library(http/websocket)*: RFC 6455 over ws:// and
wss://, as a client or as a handler in the HTTP server.

	:- use_module(library(http/websocket)).

	http_open_websocket/3		# http_open_websocket(+Url, -WS, +Opts)
	http_upgrade_to_websocket/3	# http_upgrade_to_websocket(:Goal, +Opts, +Request)
	ws_send/2					# ws_send(+WS, +Message)
	ws_receive/2				# ws_receive(+WS, -Message)
	ws_receive/3				# ws_receive(+WS, -Message, +Opts)
	ws_close/3					# ws_close(+WS, +Code, +Text)
	ws_open/3					# ws_open(+Stream, -WS, +Opts)
	ws_property/2				# ws_property(+WS, ?Property)

A message received is an option list where SWI-Prolog has a dict, such
as *[opcode(text), format(string), data("hello")]*, and *ws_send/2*
takes the same list, so SWI's echo server ports with one line changed:

```prolog
	:- use_module(library(http/http_server)).
	:- use_module(library(http/websocket)).
	:- http_handler(root(ws), http_upgrade_to_websocket(echo, []), []).

	echo(WS) :-
		ws_receive(WS, Msg),
		(	memberchk(opcode(close), Msg)
		->	true
		;	ws_send(WS, Msg),
			echo(WS)
		).

	main :- http_server(http_dispatch, [port(8080)]).
```

Each connection runs in a thread of its own, or in builds without
threads inside the server's loop, one at a time. JSON messages are
*library(json)*'s terms. The server does not check *Origin*: one that
browsers can reach should check the request's *origin(O)* before
upgrading, since any page a user visits can open a WebSocket to it.


URIs
====

	:- use_module(library(uri)).

	uri_components/2			# uri_components(?Uri, ?Components)
	uri_data/3					# uri_data(?Field, +Components, ?Data)
	uri_data/4					# uri_data(+Field, +Components, +Data, -New)
	uri_normalized/2			# uri_normalized(+Uri, -Normalized)
	uri_normalized/3			# uri_normalized(+Uri, +Base, -Normalized)
	iri_normalized/2			# iri_normalized(+Iri, -Normalized)
	iri_normalized/3			# iri_normalized(+Iri, +Base, -Normalized)
	uri_normalized_iri/2		# uri_normalized_iri(+Uri, -Normalized)
	uri_normalized_iri/3		# uri_normalized_iri(+Uri, +Base, -Normalized)
	uri_is_global/1				# uri_is_global(+Uri)
	uri_resolve/3				# uri_resolve(+Uri, +Base, -Global)
	uri_query_components/2		# uri_query_components(?String, ?Query)
	uri_authority_components/2	# uri_authority_components(?Auth, ?Components)
	uri_authority_data/3		# uri_authority_data(?Field, ?Components, ?Data)
	uri_encoded/3				# uri_encoded(+Component, ?Value, ?Encoded)
	uri_iri/2					# uri_iri(?Uri, ?Iri)
	uri_file_name/2				# uri_file_name(?Uri, ?FileName)
	uri_edit/3					# uri_edit(+Actions, +Uri, -NewUri)

RFC-3986 syntax, resolution and normalization, after SWI-Prolog's
*library(uri)*. Components come back as they appear in the URI, still
percent-encoded: only the caller knows which component it is holding,
and so which character set applies to it.

```console
	$ tpl
	?- use_module(library(uri)).
	   true.
	?- uri_components('http://www.xyz.org:81/hello?msg=Hello+World%21&foo=bar#xyz',C).
	   C = uri_components(http,'www.xyz.org:81','/hello','msg=Hello+World%21&foo=bar',xyz).
	?- uri_query_components('msg=Hello+World%21&foo=bar',Q).
	   Q = [msg='Hello World!',foo=bar].
	?- uri_resolve('../g','http://a/b/c/d;p?q',U).
	   U = 'http://a/b/g'.
	?- uri_normalized('HTTP://Example.COM/a/../b',N).
	   N = 'http://example.com/b'.
	?-
```


Simple regular expressions
==========================

This is meant as a place-holder until a proper regex package is included.

	sre_compile/2				# sre_compile(+pattern,-reg)
	sre_matchp/4				# sre_matchp(+reg,+text,-match,-rest)
	sre_substp/4				# sre_substp(+reg,+text,-prefix,-rest)

	sre_match/4					# sre_match(+pattern,+text,-match,-rest)
	sre_match_all/3				# sre_matchall(+pattern,+text,-list)
	sre_match_all_pos/3			# sre_matchall_pos(+pattern,+text,-pairs)

	sre_match_all_in_file/3		# sre_matchall_in_file(+pattern,+filename,-list)
	sre_match_all_pos_in_file/3 # sre_matchall_pos_in_file(+pattern,+filename,-pairs)

	sre_subst/4					# sre_subst(+pattern,+text,-prefix,-rest)
	sre_subst_all/4				# sre_subst(+pattern,+text,+subst,-text)

	sre_subst_all_in_file/4		# sre_subst_in_file(+pattern,+filename,+subst,-text)

```
	 * Supports:
	 * ---------
	 *   '.'        Dot, matches any character
	 *   '^'        Start anchor, matches beginning of string
	 *   '$'        End anchor, matches end of string
	 *   '*'        Asterisk, match zero or more (greedy)
	 *   '+'        Plus, match one or more (greedy)
	 *   '?'        Question, match zero or one (non-greedy)
	 *   '[abc]'    Character class, match if one of {'a', 'b', 'c'}
	 *   '[^abc]'   Inverted class, match if NOT one of {'a', 'b', 'c'}
	 *   '[a-zA-Z]' Character ranges, the character set of the ranges { a-z | A-Z }
	 *   '\s'       Whitespace, \t \f \r \n \v and spaces
	 *   '\S'       Non-whitespace
	 *   '\w'       Alphanumeric, [a-zA-Z0-9_]
	 *   '\W'       Non-alphanumeric
	 *   '\d'       Digits, [0-9]
	 *   '\D'       Non-digits
```

For example...

```console
	?- sre_compile("d.f", Reg), sre_matchp(Reg, "abcdefghi", M, Rest).
	   Reg = <$blob>(0x6AC5AAF0), M = "def", Rest = "ghi".

	?- sre_match("d.f", "abcdefghi", M, Rest).
	   M = "def", Rest = "ghi".

	?- sre_match_all("d.f", "xdafydbfzdcf-", L).
	   L = ["daf","dbf","dcf"].

	?- sre_match_all_pos("d.f", "xdafydbfzdcf-", L).
	   L = [1-3,5-3,9-3].

	?- sre_match_all("d[^c]f", "xdafydbfzdcfxddf-", L).
	   L = ["daf","dbf","ddf"].

	?- sre_subst("d.f", "xdafydbfzdcf-", P, L).
	   P = "x", L = "ydbfzdcf-".

	?- sre_subst_all("d.f", "xdafydbfzdcf-", "$", L).
	   L = "x$y$z$-".

	?- sre_match_all("\\S", "Needle In A Haystack", L).
	   L = ["N","e","e","d","l","e","I","n","A",...].

	?- sre_match_all_pos("\\s", "Needle In A Haystack", L).
	   L = [6-1,9-1,11-1].

	?- time(sre_match_all_in_file("t\\We",'thesaurus.txt',L)),
		length(L,Len),
		format("Occurrs: ~w times~n",[Len]),
		halt.
	Time elapsed 0.0463s
	Occurrs: 749 times
```

Note: if no match is found the returned *match*, *text* (and *list*) is *[]*
indicating an empty string.

Note: patterns and text are UTF-8, so *.*, classes and ranges match whole
characters and *sre_match_all_pos/3* gives character offsets, but *\s*, *\w*
and *\d* match ASCII only.

Note: if the input *text* arg is a string then the output *text* arg
is a no-copy slice of the string. So if the input is a memory-mapped
file then regex searches can be performed quickly and efficiently over
huge files.


Foreign Function Interface (libffi)
===================================

Allows the loading of dynamic libraries and calling of foreign functions
written in C from within Prolog...

	'$dlopen'/3 			# '$dlopen(+name, +flag, -handle)
	'$dlsym'/3 			# '$dlsym'(+handle, +symbol, -address)
	'$dlsym_deref'/3 		# '$dlsym_deref'(+handle, +symbol, -pointer)

The last of those reads the pointer held *in* a pointer-typed global
variable, rather than the address of the variable itself. Some libraries
hand out their singletons that way and offer no function that returns
one: GSL's interpolation types, which *library(gsl)* needs for
*spline_new/4*, are an example.

These predicates register a foreign function as a builtin and use a
wrapper to validate arg types at call/runtime...

	'$register_function'/4		# '$ffi_reg'(+handle,+symbol,+types,+ret_type)
	'$register_predicate'/4		# '$ffi_reg'(+handle,+symbol,+types,+ret_type)

The allowed types are
*sint8*, *sint16*, *sint32*, *sint64*, *sint* (native *signed int*, also *int*),
*uint8*, *uint16*, *uint32*, *uint64*, *uint* (native *unsigned int*),
*ushort*, *sshort* (also *short*), *ulong*, *slong* (also *long*),
*float*, *double*,
*bool*, (use integer 0/1 to align with C *bool* pseudo-type)
*void* (a return type only),
*cstr* (a char pointer; one returned, written to a *-cstr* output or in a
field of a struct returned by value, is the C side's to give away, and is
freed with *free()* once copied),
*ccstr* (a *const* char pointer, copied and left alone, for a string the C
side keeps),
and *ptr* (for arbitrary pointers/handles).
A NULL *cstr* or *ccstr*, returned or written to an output, makes the call
fail, as for a lookup that found nothing; from an evaluable function it
raises `evaluation_error(undefined)`. As an argument `[]` is an empty
string, not NULL: to pass NULL, declare that argument *ptr* and give 0.
Scryer's spellings are accepted too, so its declarations load unchanged:
*i8*...*i64* and *u8*...*u64* for the fixed widths, *f32* and *f64*,
*longlong*, *ulonglong*, and *char* (signed or not as the platform's C *char* is).

Assuming the following C-code in *samples/foo.c*:

```c
	double foo(double x, int64_t y)
	{
		return pow(x, (double)y);
	}

	int bar(double x, int64_t y, double *result)
	{
		*result = pow(x, (double)y);
		return 0;
	}

	char *baz(const char *x, const char *y)
	{
		char *s = TPL_malloc(strlen(x) + strlen(y) + 1);
		strcpy(s, x);
		strcat(s, y);
		return s;
	}
```

```console
	$ gcc -fPIC -c foo.c
	$ gcc -shared -o libfoo.so foo.o
```

Register a builtin function...

```console
	?- '$dlopen'('samples/libfoo.so', 0, H),
		'$register_function'(H, foo, [double, sint64], double).
	   H = 94051868794416.
	?- R is foo(2.0, 3).
	   R = 8.0.
	?- R is foo(abc,3).
	   error(type_error(float,abc),foo/2).
```

Register a builtin predicate...

```console
	?- '$dlopen'('samples/libfoo.so', 0, H),
		'$register_predicate'(H, bar, [double, sint64, -double], sint64),
		'$register_predicate'(H, baz, [cstr, cstr], cstr),
	   H = 94051868794416.
	?- bar(2.0, 3, X, Return).
	   X = 8.0, Return = 0.
	?- baz('abc', '123', Return).
	   Return = abc123.
```

Note: the foreign function return value is passed as an extra argument
to the predicate call, unless it was specified to be of type *void* or
*bool*. A *bool* return is a test, as in Scryer: the call succeeds if C
returned true and fails if it returned false. An evaluable function
returning *bool* still gives 0 or 1, and so does a *bool* output or callback.
One function can be registered as both, a goal calling the predicate and
an expression the evaluable of the same name and arity. One with the name
and arity of a builtin of its own kind is reported, as the builtin is the
one called.

An integer must fit its C type, as in Scryer: 256 as a *uint8*, -1 as any
unsigned type or 2^31 as a *sint* raises `domain_error(fixed_sized_int, N)`
rather than being cut to the type's width. So does one in a struct field,
an element of *'$array_to_pointer'/3* or *'$array_into_pointer'/3*, or a
callback's answer.


Foreign Module Interface (libffi)
=================================

This is a simplified interface to FFIs inspired by Adrián Arroyo Calle
and largely supercedes the implementation given above.

	foreign_struct(+atom, +list)
	use_foreign_module(+atom, +list)

For example...

```prolog
	:- use_foreign_module('samples/libfoo.so', [
		bar([double, sint64, -double], sint64),
		baz([cstr, cstr], cstr)
	]).
```

A library that will not open is reported with the loader's reason. As a
directive the reason is printed and loading stops there. Called as a goal,
*use_foreign_module/2* prints nothing and raises
`error(shared_object(open, Why), use_foreign_module/2)`, as *SWI-Prolog*'s
loader does, so a program can test for an optional library: see
*samples/gpt/model.pl*, which uses BLAS when it can and Prolog otherwise.

A variadic C function takes `...` where its own prototype has it, followed
by the types of the arguments it is to be called with: `printf([cstr, ...,
sint, double], sint)`. Those arguments get C's default promotions, so a
*float* is passed as a *double* and anything narrower than an *int* as an
*int*. Without the `...` such a call can fail where the platform passes
variadic arguments differently from fixed ones, as macOS on Apple silicon
does.

A pointer to one kind of C object can be given a type, written `ptr(Type)`
in place of `ptr`, with `free(Type)` for the argument of the function that
frees it:

```prolog
	:- use_foreign_module('libgsl.so', [
		gsl_matrix_alloc([ulong, ulong], ptr(gsl_matrix)),
		gsl_matrix_get([ptr(gsl_matrix), ulong, ulong], double),
		gsl_matrix_free([free(gsl_matrix)], void)
	]).
```

A *ptr(Type)* return, or an output *-ptr(Type)*, is a handle, printed as
`'$gsl_matrix'(0x...)`; for NULL its variable is left unbound, so the call's
status and other outputs still come back. A *ptr(Type)* argument raises a
type error for a handle of another type, and an existence error for one a
*free(Type)* call has freed, or any copy of it, rather than give C a
dangling pointer or free it twice. A bare address is still taken, as a
struct's or a view's is, and a handle passes as its address where a plain
*ptr* is wanted: as an argument, a struct or array field, or the address
*'$pointer_to_struct'/3* and the like read. Only *free(Type)* frees the
object, never Prolog dropping the handle. A handle is atomic, two are equal
when they are of one type and for one object, and in the standard order
they come after the atoms.

	foreign_handle(@Handle, ?Type)

succeeds if Handle is a handle, of Type. An error's culprit comes back as
`'$Type'(Address)`, as an error is passed as text. A library has three more
for objects it doesn't get or free through a typed call:

	'$foreign_wrap'(+Address, +Type, -Handle)
	'$foreign_release'(+Handle, -Address)
	'$foreign_live'(@Handle)

*'$foreign_wrap'/3* makes a handle for memory the library allocated itself,
*'$foreign_release'/2* marks a handle freed and gives back its address, for
a destructor that takes the handle's address, raising an existence error
the second time, and *'$foreign_live'/1* succeeds for a handle not freed,
for a library's own argument checks. The libraries for GSL, SQLite, DuckDB,
PostgreSQL, libcurl, ZeroMQ, GLPK, cairo, igraph, PCRE2, Graphviz, NLopt and
libxml2 hand out typed handles this way.

A C function that takes a function pointer can be given a Prolog goal:

	foreign_callback(:Closure, +ArgTypes, +RetType, -Pointer)
	foreign_callback_free(+Pointer)

*foreign_callback/4* makes a C function with that signature and unifies
Pointer with its address, to pass as a *ptr* argument or put in a struct's
*ptr* field. Each time C calls it, `call(Closure, A1, ..., An, R)` runs once
with the C arguments, and C gets back what R is bound to, an integer being
taken for a float; a *void* callback has no R. Sorting a C array of ints
with libc's qsort:

```prolog
	:- use_foreign_module('libc.so', [
		qsort([ptr, ulong, ulong, ptr], void),
		memcpy([-sint, ptr, ulong], ptr)
	]).

	peek(P, X) :- memcpy(X, P, 4, _).
	ord(<, -1). ord(=, 0). ord(>, 1).
	cmp(A, B, R) :- peek(A, X), peek(B, Y), compare(O, X, Y), ord(O, R).

	sort_ints(P, N) :-
		foreign_callback(cmp, [ptr, ptr], sint, F),
		qsort(P, N, 4, F),
		foreign_callback_free(F).
```

The types are those above but structs. A *cstr* or *ccstr* argument
arrives as an atom, the text staying C's, and a NULL one as `[]`; an output
*-T* of a number or pointer arrives as a variable, whose binding is written
through the pointer C passed, and is left alone if unbound. A string can't
be returned.

The goal runs as a query of its own under the one making the foreign call,
seeing the same database and output, and its bindings are not kept. If it
raises an error, fails or halts, C gets zero, as from every callback after
it until the foreign call returns, and then the error is raised, the call
fails or the halt happens. A callback runs only inside a foreign call on
the thread making it: from a thread C started, or a signal handler, it
gives zero and prints a warning once. Each call costs about 1.5us.

The closure is copied, so a callback lasts until *foreign_callback_free/1*,
which it may call on itself. C must not call it after that.

See *library/gsl.pl*'s *integrate/4,5*, *deriv/3,4*, *root/4* and
*minimize/5*, each taking a closure called as `call(F, X, Y)` for y = f(x).

See the *library/raylib.pl* and *samples/test_raylib1.pl* for an example
usage including passing and returning structs by value.

A struct passed by value is written `[Name, Field, ...]` and laid out as the
struct the signature names. Name may be another struct with the same
fields, as C's typedefs allow (raylib's *quaternion* for a *vector4*); one
with other fields raises `domain_error(Struct, Name)`, as in Scryer. A
struct returned by value gives its *cstr* and *ccstr* fields as text and
NULL as 0, freeing a *cstr* one as a returned *cstr* is freed.

Text C only lends is never freed, whichever type it is declared: what
*'$pointer_to_struct'/3* and *'$pointer_to_array'/4* read, as the memory
is still C's, and a callback's arguments. Text Prolog gives C, as an
argument or a struct field, lasts the call, or until
*'$free_struct_pointer'/1* for a block made for it; C must copy what it
keeps and free none of it.

See the *library/curl.pl* and *samples/test_curl.pl* for an example
usage downloading a file.

	curl_easy_perform(+Curl, :Closure, -Status)

is *curl_easy_perform/2* giving the body to `call(Closure, Bytes)` a piece
at a time, Bytes a list of byte codes. A closure that fails or raises an
error stops the transfer, and the call fails or raises it.

See the *library/plplot.pl* and *samples/test_plplot.pl* for an example
usage passing lists as C arrays to draw plots with PLplot.

A list of any length becomes a C array of one number or pointer type, each
value checked as a struct field is, with

	'$array_to_pointer'(+Type, +List, -Pointer)

and the block is freed with *'$free_struct_pointer'/1*. The other way,

	'$pointer_to_array'(+Type, +Pointer, +N, -List)

reads N values of Type from an array C wrote or handed back, a `char*`
array of type `cstr` or `ccstr` as text, none freed, and NULL as 0, and

	'$array_into_pointer'(+Type, +List, +Pointer)

writes List into memory C owns, as a callback filling a buffer C passed
it does. A Type of
`cstr` makes an array of `char*` with the text in the same block, 0 in
the list standing for NULL. A struct C hands back is read with

	'$pointer_to_struct'(+Name, +Pointer, -List)

as `[Name, Field, ...]` for a struct declared with *foreign_struct/2*,
each field where C lays it out: pointers as integers, `cstr` and `ccstr`
fields as text, neither freed, and NULL as 0. Nested structs aren't read. For a C buffer and its length, as text with a
NUL in it can't go as a `cstr`,

	'$text_to_pointer'(+Text, -Pointer, -Length)
	'$pointer_to_text'(+Pointer, +Length, -String)

copy Text's UTF-8 bytes to a block for *'$free_struct_pointer'/1* and read
Length bytes back as a string.

*library(glpk)* solves linear and mixed-integer programs with GLPK:

```prolog
	?- use_module(library(glpk)).
	?- lp_solve(max(3*X + 2*Y), [X + Y =< 4, X + 3*Y =< 6, X =< 3, X >= 0, Y >= 0], V).
	   X = 3.0, Y = 1.0, V = 11.0.
```

Constraints are `=<`, `>=` and `=:=` (or `=`) between linear expressions,
with `integer(X)` and `binary(X)` for integer variables. An infeasible
problem fails and an unbounded one raises `glpk_error(unbounded)`. Options
of *lp_solve/4* are `write_lp(File)` and `messages(true)`, and
*lp_solve_file/3* solves a CPLEX LP or MPS file.

*library(unicode)* has SWI-Prolog's interface to utf8proc: *unicode_nfc/2*
and the other normal forms, *unicode_casefold/2*, *unicode_map/3*,
*unicode_property/2* (category, width, ambiguous_width and case mappings)
and grapheme clusters with *atom_graphemes/2* and *string_graphemes/2*.

*library(pcre)* has SWI-Prolog's interface to PCRE2: *re_match/2,3*,
*re_matchsub/3,4*, *re_foldl/6*, *re_split/3,4*, *re_replace/4,5*,
*re_compile/3* and *re_flush/0*, with submatches as a list of Key-Value
pairs where SWI-Prolog has a dict:

```prolog
	?- re_matchsub("(?<y>\\d+)-(?<m>\\d+)", "on 2026-11 we", Sub).
	   Sub = [0-"2026-11",y-"2026",m-"11"].
```

*library(cairo)* draws to PNG, SVG and PDF with cairo. *cairo_png/4*,
*cairo_svg/4* and *cairo_pdf/4* call a goal with the drawing context and
write the file, the cairo_* predicates are the C functions, taking floats
for doubles, and *text_extents/3* and *font_extents/2* measure text.

*library(nlopt)* minimizes or maximizes a closure over many variables with
NLopt, picking up where GLPK's linear programs and GSL's one-variable
*minimize/5* leave off:

```prolog
	?- nlopt_minimize([[X,Y],F]>>(F is (1-X)**2 + 100*(Y-X*X)**2), [-1.2, 1], Xs, V, []).
	   Xs = [0.99998...,0.99997...], V = 2.2e-10.
	?- nlopt_maximize([[W,H],A]>>(A is W*H), [1, 1], Xs, V,
	                  [lower(0), inequality([[W,H],C]>>(C is 2*W + 2*H - 20))]).
	   Xs = [4.99999...,5.00000...], V = 25.0.
```

The closure is called as `call(F, Xs, Y)` (lambdas need library(yall)).
Options include
`algorithm(A)` by NLopt's name in lower case (ln_cobyla by default, and
ln_bobyqa, ld_lbfgs, ld_slsqp, gn_direct_l, auglag ...), `lower/1` and
`upper/1` bounds, any number of `inequality(C)` (C(Xs) =< 0) and
`equality(C)` constraints, `gradient(G)` for the gradient-based ld_
algorithms (by central differences otherwise), `local(A)`, `xtol_rel/1`,
`maxeval/1`, `seed/1` and `status(-S)`.

*library(graphviz)* draws graphs with Graphviz, from the same edge lists
and ugraphs as *library(igraph)* or from DOT source:

```prolog
	?- graphviz_render_file([a-b, b-c, c-a], svg, 'g.svg', [directed(true)]).
	?- graphviz_render([a-b], svg, SVG, [node([shape=box])]).
	?- graphviz_layout([a-b, b-c], Ps, [layout(neato)]).
	   Ps = [a-point(27.0,143.47),b-point(71.02,86.16),c-point(95.13,18.0)].
```

An edge is `A-B`, or `edge(A, B, Attributes)` for its own attributes, and
`dot(Text)` is DOT as it is. Options are `directed(Bool)`,
`layout(Engine)` (dot, neato, fdp, sfdp, circo, twopi ...), `graph/1`,
`node/1` and `edge/1` default attributes, and `nodes([V-Attributes ...])`
for single vertices. Attributes are `Name=Value`, with `html(Text)` for
an HTML-like label. *graphviz_render/4* returns text formats (svg, dot,
json, plain ...) as a string, *graphviz_render_file/4* writes any format,
*graphviz_layout/3* gives each vertex's position in points, and
*graphviz_dot/3* gives the DOT source. Errors are `graphviz_error(Message)`.

*library(igraph)* runs igraph 1.0's graph algorithms on an edge list of
`A-B` pairs or a ugraph, its vertices any terms, and gives results back
by vertex. A list with a list on the right of every pair is a ugraph:

```prolog
	?- igraph_betweenness([a-b, b-c, c-a, c-d], B).
	   B = [a-0.0,b-0.0,c-2.0,d-0.0].
	?- igraph_new([a-b, b-c, a-c], G, [weights([1, 1, 5])]),
	   igraph_shortest_path(G, a, c, Path), igraph_free(G).
	   G = ..., Path = [a,b,c].
```

*igraph_new/3* builds a handle once for many queries, directed or
weighted; every other predicate also takes the list itself. Among them
are degree, strength, betweenness, closeness, PageRank, eigenvector and
hub and authority scores; components, louvain, leiden and label
propagation communities and modularity; shortest paths, distances,
diameter, spanning trees and maximum flow; cliques, colouring,
isomorphism, DAGs and topological sorting, bridges and articulation
points. Weights are lengths for paths, the diameter, spanning trees,
betweenness and closeness, capacities for maximum flow, and strengths
elsewhere. Distributions packaging igraph 0.10 aren't supported, as 1.0
changed its API.

*library(llm)* talks to a large language model over the OpenAI-style
HTTP API that llama.cpp's `llama-server`, Ollama, LM Studio and hosted
services all serve, so a local model needs no C binding:

```prolog
	?- llm_ask("Capital of France? One word.", R, [temperature(0)]).
	   R = "Paris".
	?- llm_ask("Pick a colour.", R, [grammar('root ::= "red" | "green"')]).
	   R = "red".
	?- llm_json("Ann is 30.", '{"type":"object","properties":{"age":{"type":"integer"}}}', J, []).
	   J = pairs([string("age")-number(30)]).
```

The server is `http://127.0.0.1:8080/v1`, llama-server's default, unless
the `base_url(URL)` option or `LLM_BASE_URL` says otherwise, and
`LLM_API_KEY` or `api_key(Key)` gives a bearer token. *llm_chat/3* takes
`Role-Content` messages, *llm_complete/3* continues a prompt, and
*llm_embedding/3* returns a vector of floats. Options include `model/1`,
`temperature/1`, `max_tokens/1`, `seed/1`, `stop/1`, `json_schema/1`,
`grammar/1` (llama-server's GBNF) and `response(-JSON)` for the whole
reply; *llm_set_options/1* sets defaults.

With `tools(Tools)`, each `tool(Name, Description, Schema, Goal)`, the
model may ask for tool calls instead of replying: *llm_chat/3* then gives
`tool_calls([call(Id, Name, Args), ...])`. *llm_agent/4* runs them and
asks again until the reply is text:

```prolog
	weather(pairs(Ps), Result) :- memberchk(string("city")-string(C), Ps), forecast(C, Result).

	?- llm_agent([user-"Weather in Paris?"],
		[tool(weather, "Weather in a city", '{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather)],
		Reply, [max_steps(5)]).
```

Each call runs as `call(Goal, Args, Result)`, Args being the model's
arguments as a `json_chars//1` term, in user unless Goal is qualified.
The model only picks a tool and its arguments, never a goal. Arguments
that don't fit the schema (types, required properties, enums), an unknown
tool, and a tool that fails, raises an error or gives a Result that is
neither text nor JSON go back to the model as an error for it to correct. `messages(-All)` gives the whole conversation.
llama-server takes tool calls by default, as do Ollama, LM Studio and
hosted services; vLLM needs `--enable-auto-tool-choice`.

*library(mcp)* serves the same tool list to Model Context Protocol
hosts, such as Claude Desktop and IDEs, with *mcp_serve(Transport,
Tools, Options)*. Over `stdio` the host starts `tpl` and stdout carries
the protocol alone, so `user_output` is stderr while it serves. Over
`http(Port)` it answers POSTed JSON-RPC on `/mcp`, on 127.0.0.1 only
unless `token(Token)` is given for clients to present as a bearer token,
and refuses Origin headers that aren't loopback or listed in
`origins/1`. Each POST is answered on a thread of its own, so a slow
tool holds up no other request. Hosts of both protocol eras are served:
legacy ones (2024-11-05 to 2025-11-25) by `initialize`, and modern ones
(2026-07-28), which name the version on each request, with
`server/discover`; over HTTP a modern request's `Mcp-Method`, `Mcp-Name`
and `Mcp-Param-` headers (for schema properties marked `x-mcp-header`)
must match its body. A tool whose goal is an *actor_call/3* to
`Name@Node` puts a whole cluster behind one endpoint:

```prolog
	main :- mcp_serve(stdio, [tool(weather, "Weather in a city",
		'{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather)], []).
```

Arguments that don't fit the schema, and a tool that fails, raises an
error or gives a Result that is neither text nor JSON, come back marked
`isError` for the model to correct.

*library(a2a)* serves an agent to A2A (Agent2Agent) clients, such as
other agent frameworks, with *a2a_serve(http(Port), Agent, Options)*: its
Agent Card at `/.well-known/agent-card.json`, and A2A 1.0's JSON-RPC
methods `SendMessage`, `GetTask`, `ListTasks`, `CancelTask`,
`SendStreamingMessage` and `SubscribeToTask` on `/a2a`, the last two as
Server-Sent Events, and the same over HTTP+JSON at paths under it, such as
`POST /a2a/message:send` and `GET /a2a/tasks/{id}`; `bindings/1` serves
one of them, or sets their order in the card. Each task is an actor on a
thread of its own, so it needs threads. Agent is `tools(Model, Tools)`,
the tools *llm_agent/4*
takes and Model its options, each message a task with the turns before
it in its context as history, or `goal(Goal)`, called as
`call(Goal, Parts)` for each task, which may ask the client and wait for
the answer:

```prolog
	greet(_) :- a2a_ask("Your name?", [text(Name)|_]), format(string(S), "Hello, ~s", [Name]), a2a_reply(S).

	main :- a2a_serve(http(9999), goal(greet), [card(card(greeter, "Greets you", '1.0.0', [], []))]).
```

Parts are `text(String)`, `data(JSON)`, `url(URL, Opts)` and
`raw(Bytes, Opts)`. Goal reports with *a2a_status/1*, *a2a_artifact/2,3*
and *a2a_reply/1*, refuses with *a2a_reject/1*, and fails the task if it
fails or raises, what it raised being printed on the server with the
task's id and not sent; *a2a_task/2* gives its ids and
*a2a_message_id/1* the id of the message it last took. A part whose
media type the card's input modes don't name is refused, as the Python
SDK's main branch refuses it.
Each request but the card's is read and answered on a thread of its own,
so a slow client, a SendMessage waiting for its task, or a stream, holds
up no other, and *CancelTask* kills the task's actor. A stream carries
the task, then each change to its status and artifacts till it ends or
asks for input, a subscription to a task already asking till it ends,
with a comment after `keep_alive(Secs)` of quiet so that proxies keep it
open. As with MCP it listens on 127.0.0.1 only unless given
`token(Token)`, or
`tokens([Token-Caller, ...])` to keep callers' tasks apart, and
`max_tasks/1`, `max_body/1`, `ask_timeout/1` and `keep/2` bound what
clients can hold. `max_tasks/1`, `keep/2` and `max_spawned/1`, the
requests served at once, count each caller's alone, and requests with
no valid token have a count of their own.

`group(Group)` as the Agent puts a process group's members behind one
endpoint: each task goes to one member on this node or a trusted peer,
which gets `a2a(Group, Parts, Info)` and answers `reply(Parts)`,
`reject(Parts)` or `error(E)`, as *a2a_forward/2,4* sends it; a goal may
call that to route a task itself. `group(Group)` among the tools of
`tools(Model, Tools)` lets the model route instead: each distinct member
card, `[name(N), description(D)]` with an optional `schema(S)`, is a
tool, sent the model's arguments as an MCP tool would be. The default
card, or a `card(Card)` whose skills hold `group(Group)`, then lists a
skill for each such card, read at each request and signed again only
when the list changes.

With `push(Options)` it also serves push notifications: a client registers
a webhook for a task, with `CreateTaskPushNotificationConfig` or inside
its message, and is POSTed the task and then each change till it ends,
with retries, from one sender for each task, at most `max_tasks/1` of
them for a caller. Webhooks get requests only at public addresses, unless
`addresses/1` names other *ip_class/2* classes, checked at each connect
through *http_open/3*'s `address_filter/1`.

With `extended_card(Card)` and a token it serves an extended card to
callers with a token, through `GetExtendedAgentCard`: a card term, or a
goal giving each caller its own, and the public card says so.

With `sign(Key, [kid(Kid)])` and `url(URL)` it signs its cards, as A2A's
section 8.4 has it: a JWS over the card made canonical by
*json_canonical//1*, with a P-256, P-384, P-521 or RSA key that
*load_private_key/3* reads, an RSA one of 2048 bits or more, and over the Python SDK's form of it too
where that differs. A client given `keys([Kid-Key, ...])` takes only a
card that one of those keys signed.

The calling side asks other A2A agents by the URL their card is under,
through the card's first JSON-RPC or HTTP+JSON interface. *a2a_card/2,3*
fetches the card, kept while its `Cache-Control` and `Age` allow, and
*a2a_extended_card/3* the extended card, given a token.
*a2a_send(URL, Parts, Reply, Options)* sends a message and gives
`task(Id, ContextId, State, Info)` or `message(Parts, Info)`, and
*a2a_get/3* and *a2a_cancel/3* read and cancel a task. *a2a_stream/4*
calls a goal on each event of a stream as it comes. *a2a_actor/2* makes
an agent an actor: each call starts a task in the caller's context, one
that asks for input replying `ask(TaskId, Parts)`, which a call
`answer(TaskId, Parts)` continues. *a2a_tool/2* makes an agent a tool
for *llm_agent/4* or *mcp_serve/3*:

```prolog
	?- a2a_send('http://127.0.0.1:9999', "hi", R, []).
	   R = task("9c1f...","51d0...",input_required,[message([text("Your name?")]),...]).
	?- a2a_actor('http://127.0.0.1:9999', P),
	   actor_call(P, "hi", ask(Id, Q), 60), actor_call(P, answer(Id, "Ann"), R, 60).
```

*library(sgml)* reads XML and HTML with libxml2 into the
`element(Name, Attributes, Content)` terms of SWI-Prolog's library(sgml),
text and attribute values as strings, and runs XPath over them:

```prolog
	?- load_xml("<a href='x'>hi <b>there</b></a>", DOM, []).
	   DOM = [element(a,[href="x"],["hi ",element(b,[],["there"])])].
	?- findall(H, xml_xpath(file('page.html'), '//a/@href', H, [dialect(html)]), Hs).
```

A source is `file(F)`, `stream(S)`, `string(Text)`, an atom naming a
file, or the document's text itself. *load_html/3* recovers from what
isn't well formed, as browsers do. Options include `space(remove)` to
trim text and drop blank text, `cdata(atom)` and `attribute_value(atom)`
for atoms instead of strings, and for *xml_xpath/4* `dialect(html)` and
`namespaces([Prefix=URI ...])`. *xml_xpath/3,4* gives each element as a
term, attributes as their values, and numbers, strings and booleans as
they are. *xml_write/3* writes a document back, escaped and indented.
External entities and DTDs are never fetched, and errors are
`xml_error(Line, Message)`.

*library(duckdb)* runs DuckDB, the embedded analytical database, which
also queries CSV, Parquet and JSON files in place:

```prolog
	?- duck_open(':memory:', DB),
	   duck_query(DB, 'select region, sum(amount) from \'sales.csv\' group by 1', Row).
	   DB = ..., Row = row("north",1200.5) ; ...
```

A database is a file or `':memory:'`. Rows come back as `row(...)` typed
by column, with dates as `date(Y,M,D)`, timestamps as
`timestamp(Y,M,D,H,Mn,S)`, lists as lists, a DECIMAL past 15 digits as a
string and NULL as `'$null$'`; other statements give `affected(N)`.
Parameters go apart from the SQL with *duck_query/4*, *duck_transaction/2*
rolls back on failure, an error, or a statement in it that failed, and
errors are `duckdb_error(Message)`. STRUCT, MAP and other types it doesn't
read are cast in the SQL, as `x::VARCHAR`.

*library(postgres)* is a PostgreSQL client over libpq. Rows come back on
backtracking as `row(...)`, typed by column, and other statements give
`affected(N)`:

```prolog
	?- pg_connect('host=localhost dbname=test', C),
	   pg_query(C, 'select id, name from people where id > $1', [10], Row).
	   C = ..., Row = row(11,"Ann") ; ...
```

NULL is `'$null$'`, and a numeric past a float's 15 digits comes back as
a string. *pg_transaction/2* runs a goal between BEGIN and COMMIT,
rolling back if it fails or raises, or if a statement in it failed even
where the goal caught the error. Errors are `pg_error(SQLSTATE,
Message)`, and the server's notices are informational messages, which
`-q` hides.

*library(zmq)* is ZeroMQ messaging: *zmq_context/1*, *zmq_open/3* for a
socket of a type (req, rep, pub, sub, push, pull, dealer, router ...),
*zmq_bind/2* and *zmq_connect/2*, *zmq_send/2,3* and *zmq_recv/2,3* of
text as UTF-8, *zmq_send_multipart/2*, *zmq_recv_multipart/2*,
*zmq_subscribe/2* and *zmq_set_option/2*. A receive that times out fails.

This is an example using SQLITE. Given the code in *samples/sqlite3.pl*...

```prolog
	:- use_module(library(sqlite3)).

	run :-
		test('samples/sqlite3.db', 'SELECT * FROM company').

	test(Database, Query) :-
		sqlite_flag('SQLITE_OK', SQLITE_OK),
		sqlite3_open(Database, Connection, Ret), Ret =:= SQLITE_OK,
		bagof(Row, sqlite3_query(Connection, Query, Row, _), Results),
		writeq(Results), nl.
```

Run...

```console
	$ tpl -g run,halt samples/sqlite3.pl
	[[1,'Paul',32,'California',20000.0],[2,'Allen',25,'Texas',15000.0],[3,'Teddy',23,'Norway',20000.0],[4,'Mark',25,'Rich-Mond ',65000.0],[5,'David',27,'Texas',85000.0],[6,'Kim',22,'South-Hall',45000.0]]
```

	sqlite3_exec(+Connection, +SQL, :Closure)

runs each statement of SQL, calling `call(Closure, Values, Names)` for each
row one gives, every value as text, as SQLite's exec callback has it, and
NULL as `'(void)'`. A closure that fails or raises an error stops SQLite,
so none of the statements after run, and the call fails or raises it. An
SQL error raises `sqlite_error(Code, Message)`. The closure's bindings are
not kept, so one collecting rows asserts them.


ISO Prolog Multithreading
=========================

Start independent (shared state) Prolog queries as dedicated POSIX
threads and communicate via message queues. Note: the database *is*
shared. These predicates conform to the *ISO Prolog multithreading
support* standards proposal (ISO/IEC DTR 13211–5:2007), now lapsed.
Note: a thread is also a queue and a mutex. Note this is an expired
ISO standards proposal but is commonly supported.

	thread_create/3				# thread_create(:callable,--thread,+opts)
	thread_create/2				# thread_create(:callable,--thread)
	thread_signal/2				# thread_signal(+thread,:callable)
	thread_join/2				# thread_join(+thread,-term)
	thread_cancel/1				# thread_cancel(+thread)
	thread_detach/1				# thread_detach(+thread)
	thread_self/1				# thread_self(-thread)
	thread_exit/1				# thread_exit(+term)
	thread_sleep/1				# thread_sleep(+integer)
	thread_yield/0				# thread_yield
	thread_property/2			# thread_property(+thread,+term)
	thread_property/1			# thread_property(+term)
	thread_local/1				# thread_local(+predicate_indicator)

	thread_send_message/2		# thread_send_message(+queue,+term)
	thread_send_message/1		# thread_send_message(+term)
	thread_get_message/2		# thread_get_message(+queue,?term)
	thread_get_message/1		# thread_get_message(?term)
	thread_peek_message/2		# thread_peek_message(+queue,?term)
	thread_peek_message/1		# thread_peek_message(?term)

A *thread_local/1* predicate, as in *SWI-Prolog*, is dynamic with the
clauses each thread asserts kept to itself: a thread starts with none of
them, and they go when it ends.

The read-only flag *cpu_count_performance* is the number of performance
cores on a chip that mixes those with efficiency cores (Apple silicon,
Intel hybrid, Arm big.LITTLE), and of all online CPUs elsewhere. It is the
size for a pool of busy threads, which the slower cores would only hold
back. There is deliberately no *cpu_count* flag, as in *SWI-Prolog*,
since a pool as wide as every CPU runs slower on such a chip.

The flag *stack_limit* is how many bytes a query's stacks may use before
it gets *resource_error(stack)*, as in *SWI-Prolog*, so endless recursion
ends in an error rather than taking all of memory. It starts as half the
machine's memory, or none on *WASM*. 0 is no limit, as is starting with
*--nolimit*. Each thread, task and engine is counted by itself. What isn't
on the stacks, such as facts and long strings, isn't counted.

Where 'opts' can be *alias(+atom)*, *at_exit(:term)*, *detached(+boolean)*
(the default is *NOT* detached, ie. joinable) and/or *stack_limit(+integer)*,
a cap in bytes on what the thread's query may have in use, past which it
gets *resource_error(stack)*, as in *SWI-Prolog*. That is then its own
*stack_limit* flag; without the option it has the one every query shares.
As there, a goal that succeeds or calls `thread_exit/1` with choices left
runs the `setup_call_cleanup/3` cleanups they hold before its `at_exit`
goal, and the first exception one throws becomes the thread's status.
Note: `thread_cancel/1` does not exist in some other Prologs and does not
rightly belong in any standards proposal. It asks the thread to stop, as
if it had been signalled with `thread_exit(cancelled)`: the thread stops
at its next goal even if busy or blocked, can't catch it, and runs its
`at_exit` goal. It is also detached, so it goes away without a join,
unless one is already waiting, which then gets `exited(cancelled)`.

As in *SWI-Prolog*, a *thread_signal/2* reaches a thread blocked reading a
stream or in a socket accept: the read is interrupted (by SIGUSR2, with
a handler that does nothing), the signal's goal runs, and the read or
accept carries on unless the goal threw. So with *flush_output/1* waiting
for room on a socket, but a write there is finished first, as what has
gone can't be taken back: to end one whose far end isn't reading, close
the stream, use a time limit or *thread_cancel/1*. A thread that runs its
tasks in *task_wait/0* is reached too. A cancel ends the thread and its
tasks with it, even one that never yields.

As in *SWI-Prolog*, a thread that loads a file, or uses a module, that
another thread is still loading waits for it and then has it loaded,
unless that thread may itself be waiting for a load of this one's, as when
two files use each other. So a file's directives shouldn't wait for a
thread, message or mutex that may be waiting for the file.

These are non-standard but *SWI-Prolog* compatible:

	thread_join/1				# thread_join(+thread)
	thread_get_message/3		# thread_get_message(+queue,?term,+opts)
	sig_atomic/1				# sig_atomic(:callable)

Where 'opts' can be *timeout(+float)* to specify a timeout in seconds,
or *deadline(+float)* to give up at that time on *get_time/1*'s clock.
With both, the earlier wins.

*sig_atomic/1* runs its goal as *once/1* does, with any *thread_signal/2*
sent meanwhile held until the goal is done, even one sent while it
blocks. *setup_call_cleanup/3* holds them the same way from the start of
its Setup until its cleanup is registered, so a signal cannot throw
after Setup has taken a resource such as a mutex. A
*call_with_time_limit/2* that runs out meanwhile waits too, and is
dropped if its own goal ends first. Unlike in *SWI-Prolog*, *abort/0*
is not held.

Create a stand-alone message queue.
Note: a queue is also a mutex.

	message_queue_create/2		# message_queue_create(--queue,+opts)
	message_queue_create/1		# message_queue_create(--queue)
	message_queue_destroy/1		# message_queue_destroy(+queue)
	message_queue_property/2	# message_queue_property(+queue,+term)

Where 'opts' can be *alias(+atom)*. The properties are *alias(A)* and
*size(N)*. As in *SWI-Prolog*, *message_queue_property/2* also takes a
thread or its alias for the thread's own queue; with the queue unbound
it enumerates only stand-alone queues.

Create a stand-alone mutex...

	mutex_create/2				# mutex_create(--mutex,+opts)
	mutex_create/1				# mutex_create(--mutex)
	mutex_destroy/1				# mutex_destroy(+mutex)
	mutex_property/2			# mutex_property(+mutex,+term)
	with_mutex/2				# with_mutex(+mutex,:callable)

	mutex_trylock/1				# mutex_trylock(+mutex)
	mutex_lock/1				# mutex_lock(+mutex)
	mutex_unlock/1				# mutex_unlock(+mutex)
	mutex_unlock_all/0			# mutex_unlock_all

Where 'opts' can be *alias(+atom)*. Use of mutexes other than
*with_mutex/2* should generally be avoided. A mutex is held by a task, or
by a thread's own query, so the tasks of one thread exclude each other as
threads do. A task that ends or is cancelled releases what it holds. A
query that can't yield, the thread's own or one a task runs inside it,
as for portray/1 or a foreign callback, waits for a mutex as a thread
does, and is refused one a suspended task of that thread holds, as
waiting for it there would never end.

For example...

	```console
	?- thread_create((format("thread_hello~n",[]),sleep(1),format("thread_done~n",[]),thread_exit(99)), Tid, []), format("joining~n",[]), thread_join(Tid,Status), format("join_done~n",[]).
	joining
	thread_hello
	thread_done
	join_done
	   Tid = 1, Status = exited(99).
	?-
	```

Concurrent Tasks
================

Co-operative multitasking is available in the form of light-weight
coroutines that run until they yield either explicitly or implicitly
(when waiting on an event of some kind using pol() where available).

	task_call/[1-8]	        # concurrent form of call/1-n
	tasklist/[2-8]          # concurrent form of maplist/1-n
	task_wait/0             # run tasks until this one's own are done
	task_end_wait/0         # release the owner from task_wait/0 early
	task_yield/0            # let the other tasks have a turn
	task_fork/0             # run the rest of the clause as a new task

These, with *task_send/2* and *task_recv/1,2* below, were *call_task/N*,
*wait/0*, *end_wait/0*, *yield/0*, *fork/0*, *send/2* and *recv/1,2*
before taking the *task_* prefix. That leaves the plain names free for
programs and libraries to define, an actor library's *send/2* for one.

*task_fork/0* fails in the caller and starts a task that runs the rest of
the clause, with copies of the values its variables have, as in
`( between(1, 4, I), task_fork, work(I), fail ; true ), task_wait`. In a
goal that *call/N*, *findall/3* or another builtin builds at run time, the
task runs the rest of that goal only. A *catch/3* the fork is inside does
not catch the task's errors.

A task that never yields keeps its thread's other tasks waiting. Setting
the flag *task_time_slice* to a number of milliseconds (0, the default,
turns it off) makes a task that has run that long give way. The check is
made every 100,000 goals, after a builtin, so one long builtin still runs to
the end. With slices, code between two yields no longer runs in one piece:
wrap a read followed by a write in *with_mutex/2*, or in *sig_atomic/1*,
inside which a task is not preempted, as it is not in a
*setup_call_cleanup/3* Setup or while its thread's tables are being
completed. That covers only preemption: a goal inside *sig_atomic/1*
that yields by itself, as *sleep/1*, a read that waits, *task_recv/2*
or a mutex another task holds do, still lets the thread's other tasks
run there. Each task has global variables of
its own, as each thread and engine does: tasks share values through the
blackboard, messages or the database.

An example:

```prolog
	:-use_module(library(http)).

	geturl(Url) :-
		http_get(Url,_Data,[status_code(Code),final_url(Location)]),
		format("Job [~w] ~w ==> ~w done~n",[Url,Code,Location]).

	% Fetch each URL in list sequentially...

	test54 :-
		L = ['www.google.com','www.bing.com','www.duckduckgo.com'],
		maplist(geturl,L),
		write('Finished\n').

	$ tpl samples/test -g "time(test54),halt"
	Job [www.google.com] 200 ==> www.google.com done
	Job [www.bing.com] 200 ==> www.bing.com done
	Job [www.duckduckgo.com] 200 ==> https://duckduckgo.com done
	Finished
	Time elapsed 0.663 secs

	% Fetch each URL in list concurrently...

	test56 :-
		L = ['www.google.com','www.bing.com','www.duckduckgo.com'],
		tasklist(geturl,L),
		write('Finished\n').

	$ tpl samples/test -g "time(test56),halt"
	Job [www.duckduckgo.com] 200 ==> https://duckduckgo.com done
	Job [www.bing.com] 200 ==> www.bing.com done
	Job [www.google.com] 200 ==> www.google.com done
	Finished
	Time elapsed 0.33 secs
```

GUSTTO: unifying threads and tasks
===================================

GUSTTO gave a thread its own scheduler and gave tasks the same
suspend/resume, timer and mailbox machinery threads already had, so a
cooperative task and a real thread can address and message each other
the same way. Full design history is in `docs/DESIGN-GUSTTO.md`.

Every query - task, thread, or plain top-level - has a *qid*, usable
as an address once it calls `task_self/1` to learn its own:

	task_self/1				# task_self(-integer)
	task_create/2			# task_create(:callable,-integer)
	task_send/2				# task_send(+integer,+term)
	task_recv/1				# task_recv(?term)
	task_recv/2				# task_recv(?term,+opts)
	task_cancel/1			# task_cancel(+integer)

`task_recv/1` never blocks; `task_recv/2` does, with *timeout(+float)* in opts
for a bound or none for indefinite. Selective receive scans the
mailbox in place - a message that does not match stays where it is.
With *any(+list)* in opts a message matches if it unifies with any of
the patterns: the earliest such message is taken, and the first pattern
it unifies with, as well as the first argument; *any([])* with a timeout
just waits. With *from(?integer)* the sender's qid is unified too, so a
bound one takes only that sender's messages. A sender that never called
`task_self/1` gets its qid when it sends, so it can be answered.
Outside a task, as in a directive or a thread's own goal, `task_recv/2`
runs the thread's tasks while it waits, as `task_wait/0` does, so one of
them can be what answers, and a send from another thread wakes it at once.
`task_create/2` hands back the new task's qid immediately, unlike
`task_self/1`, which only the task itself can call. `task_cancel/1`
works across threads. From the task's own thread it lands at the task's
next scheduling checkpoint; from another it lands at the task's next goal
too, so a task that never yields can still be cancelled. Either way it
lands between goals, never in the middle of a builtin. It lands as
`unwind(abort)`, thrown at the task's next goal, so
`setup_call_cleanup/3` cleanups and `catch/3` recoveries run as for
`abort/0`, and the task then ends. A task actor's cancel is a kill:
`catch/3` passes it by, as it does a thread actor's, and only cleanups run.
A task whose goal succeeds with choices left runs their cleanups first,
as a thread does.

`library(actors)` builds Erlang-style actors on this; see [Actors](#actors).

Actors
======

`library(actors)` gives Erlang-style actors on top of
[GUSTTO](#gustto-unifying-threads-and-tasks), under one kind of Pid, a
task id, whether an actor is a task or a thread, so links,
monitors, calls and one supervisor work across both. An actor is a task
unless spawned with *thread(true)*. A thread gives real parallelism, at
whatever ceiling the platform puts on live threads; a task trades that
for scale, as tasks are heap-allocated query structs and there can be
millions of them. An actor that does not trap exits dies when one it is
linked to dies abnormally, with the same reason, so a group fails
together, and `actor_flag(trap_exit, true)`, or *trap_exit(true)* at
spawn, turns that into an `exit(Pid, Reason)` message. Reason is `true`,
`false` or `exception(E)` for how the actor's goal ended, `cancelled`
after `thread_cancel/1` or `task_cancel/1`, and `noproc` for a link to
an actor that had already ended. Only a goal that succeeded is a normal
end. A directive or a thread's own goal always gets the message, as
nothing can make it die. As in Erlang, links are a set, and a send to an
actor that has ended succeeds and is dropped.

	actor_spawn/2,3			# actor_spawn(:callable,-integer[,+opts])
	actor_self/1			# actor_self(-integer)
	actor_send/2			# actor_send(+integer,+term)
	actor_recv/1,2			# actor_recv(?term[,+opts])
	actor_link/1			# actor_link(+integer)
	actor_unlink/1			# actor_unlink(+integer)
	actor_monitor/2			# actor_monitor(+integer,-ref)
	actor_demonitor/1,2		# actor_demonitor(+ref[,+opts])
	actor_flag/2			# actor_flag(trap_exit,?boolean)
	actor_exit/2			# actor_exit(+integer,+reason)
	actor_call/3,4			# actor_call(+integer,+request,?reply[,+timeout])
	actor_reply/2			# actor_reply(+from,+reply)
	actor_register/2		# actor_register(+atom,+integer)
	actor_unregister/1		# actor_unregister(+atom)
	actor_whereis/2			# actor_whereis(+atom,-integer)
	actor_alive/1			# actor_alive(+integer)
	actor_property/2		# actor_property(+integer,?property)
	actor_send_after/4		# actor_send_after(+seconds,+integer,+term,-tref)
	actor_cancel_timer/1	# actor_cancel_timer(+tref)
	supervisor_start/2,3	# supervisor_start(+list,-integer[,+opts])
	supervisor_stop/1		# supervisor_stop(+integer)
	supervisor/2			# supervisor(+list,+opts)
	supervisor_start_child/3	# supervisor_start_child(+integer,+child,-integer)
	supervisor_terminate_child/2	# supervisor_terminate_child(+integer,+integer)
	supervisor_children/2	# supervisor_children(+integer,-list)

Spawn options are *link(true)*, *monitor(-Ref)*, *name(N)*,
*thread(true)* and *trap_exit(true)*, all in place before the actor
first runs; `actor_recv/2` takes those of `task_recv/2`. A monitor
is one-way: when the actor ends the watcher gets `down(Ref, Pid,
Reason)`, at once with `noproc` if it already had, and
`actor_demonitor(Ref, [flush])` also takes a delivered one out of the
mailbox. `actor_exit(Pid, kill)` ends an actor as `killed` whether it
traps or not, and whatever its goal catches, though its cleanups run;
any other reason is an exit signal as from a linked death.
For `actor_call/3,4` the callee gets `'$call'(From, Request)` and answers
with `actor_reply(From, Reply)`. The timeout is in seconds, or
`infinite`, and 5 if not given. A call that times out raises
`timeout_error(actor_call, Pid)`, one whose callee dies raises
`actor_error(Pid, Reason)`, and one to an actor already gone
`existence_error(actor, Pid)`.

A supervisor's child is a goal, or `child(Goal, Opts)` with spawn
options, *name(N)* among them, *restart(Type)* and *shutdown(T)*.
*permanent*, the default, restarts it however it ended, *transient*
only if it ended abnormally (not `true`, `shutdown` or `shutdown(_)`),
and *temporary* never. The supervisor's *strategy(S)* says which
children a death restarts: *one_for_one*, the default, only the one
that died, *one_for_all* all of them, and *rest_for_one* it and those
started after it; the others are stopped and started again in their
order, but temporary ones. *max_restarts(N)* in *period(Seconds)*, 5 in
5 by default, counts a restart of several as one, and a child that cannot
start again as another, as Erlang's retry does, and running out ends
the supervisor as `exception(max_restarts)`. It traps exits, and its
children die with it. It stops children the last started first, each
gone before the next: at once as `shutdown`, or with *shutdown(T)* by
an exit signal `shutdown`, which one that traps has T seconds to end
on, or as long as it needs for `infinite`, before it is killed.
`supervisor_start_child/3` adds a child last, a child that
`supervisor_terminate_child/2` stops is not restarted, and
`supervisor_children/2` gives `Pid-Spec` pairs in the order started.
`supervisor/2` is a supervisor as a goal, to be the child of another
with *shutdown(infinite)*: an abnormal exit from a linked actor that is
not its child, such as the supervisor above it, stops its children and
ends it with that reason.
`supervisor_start/2,3` returns once the children have started, a nested
supervisor's own and a server's `init` included, so their names can be
used at once. A child
that cannot start, such as one whose name is taken, stops those started
before it, and its error is raised.

`actor_send_after/4` sends a message after a delay in seconds and gives
a ref that `actor_cancel_timer/1` takes; the cancel fails if the timer
has already fired. A timer is kept by the thread that set it, so it
outlives an actor that set it and ended but not that thread, and fires
while that thread receives. One to a Pid costs about what its message
does, and those due together go in the order of their due times; one to
a name is a task, as it looks the name up when it fires. Its delay
counts from the call, to the millisecond, on the monotonic clock.

A name, as Erlang's `register/2`, stands for a Pid wherever one is taken
and is looked up at the call; one nobody holds raises
`existence_error(actor, Name)`. An actor holds one name, a name one
actor, and an actor that ends drops its name. A name that is already a
thread, queue or mutex alias is refused, and a thread actor's name is not
its thread's alias. `actor_property/2` gives *mailbox_size(N)*,
*links(L)*, *monitors(L)* of the actors it watches, *monitored_by(L)*,
*name(N)*, *trap_exit(B)* and *backend(task|thread)*, for an actor that
has not ended.

```prolog
:- use_module(library(actors)).

adder :- actor_recv('$call'(From, add(X, Y))), Z is X + Y, actor_reply(From, Z), adder.

:- actor_spawn(adder, Pid), actor_call(Pid, add(1, 2), Z), writeln(Z).
```

See [samples/actor_server.pl](samples/actor_server.pl) for a key-value
store on `library(gen_server)`, below, under a supervisor,
[samples/actor_lock.pl](samples/actor_lock.pl) for a code lock on
`library(gen_statem)`, [samples/fireflies.pl](samples/fireflies.pl) for
task actors on a thread actor per core flashing into step across
threads, and [samples/skynet.pl](samples/skynet.pl) for a tree of a
million actors.

Servers: library(gen_server)
----------------------------

`library(gen_server)` is Erlang's gen_server over `library(actors)`: a
server is an actor that keeps a state and hands each message to a
handler. The handler is a closure, called with one more argument as
`init(Arg, S)` for the first state, `call(Request, From, S0, Result)`,
`cast(Msg, S0, Result)`, `info(Msg, S0, Result)` for any other message,
and `terminate(Reason, S)` last, which may fail. A call's Result is
`reply(Reply, S)`, `noreply(S)`, `stop(Reason, Reply, S)` or
`stop(Reason, S)`, and a cast's or an info's `noreply(S)` or
`stop(Reason, S)`. `noreply(S)` leaves the caller waiting for
`gen_server_reply(From, Reply)`, which the handler can give later.
`reply(Reply, S, T)` and `noreply(S, T)` add an idle timeout, as
Erlang's do: if no message comes in T seconds, `info` gets `timeout`.

	gen_server_start/3,4	# gen_server_start(:callable,+term,-integer[,+opts])
	gen_server_call/3,4		# gen_server_call(+integer,+request,?reply[,+timeout])
	gen_server_cast/2		# gen_server_cast(+integer,+term)
	gen_server_reply/2		# gen_server_reply(+from,+reply)
	gen_server_stop/1,3		# gen_server_stop(+integer[,+reason,+timeout])
	gen_server/2			# gen_server(:callable,+term)

`gen_server_start/3,4` takes `actor_spawn/3`'s options and *timeout(T)*,
and returns once `init` has given the first state; it fails if `init`
failed and raises what it threw. A server still in `init` after T
seconds is killed and its start raises `timeout_error(gen_server_start,
Pid)`. A stop with `true` ends the server normally, and any other
reason ends it as `actor_exit/2` would. A handler that throws E or fails
ends it as `exception(E)` or `false`, and a caller waiting on it gets
`actor_error(Pid, Reason)`. `terminate` runs in all of these, but not
when the server is killed. `gen_server_stop/1,3` stops a server as
`true`, or as Reason within Timeout seconds or `infinite`, and waits for
it to end. `gen_server/2` is a server as a goal, for a supervisor's
child, and a supervisor waits for its `init` too. A server's parent is
whoever started it, and one that traps exits ends when its parent sends
it one, after `terminate`, as OTP's does, so a supervisor's
*shutdown(T)* reaches the `terminate` of a child that traps.

```prolog
:- use_module(library(gen_server)).

counter(init(N, N)).
counter(call(inc, _, N, reply(N1, N1))) :- N1 is N + 1.
counter(cast(add(K), N, noreply(N1))) :- N1 is N + K.

:- gen_server_start(counter, 0, P), gen_server_cast(P, add(2)), gen_server_call(P, inc, N), writeln(N), gen_server_stop(P).
```

State machines: library(gen_statem)
-----------------------------------

`library(gen_statem)` is Erlang's gen_statem over `library(actors)`, as
with its handle_event_function: a machine keeps a state S and data D and
hands each event to a handler, a closure called with one more argument
as `init(Arg, Result)`, `event(Type, Content, S, D, Result)` and
`terminate(Reason, S, D)`. Type is `call(From)`, `cast`, `info` for any
other message, `timeout`, `state_timeout`, `timeout(Name)`, `internal`,
or `enter` with the state left as Content when the handler's
`state_enter` succeeds. `init` gives `ok(S, D)` or `ok(S, D, Actions)`,
and an event `next_state(S, D)`, `keep_state(D)`,
`keep_state_and_data`, each with an optional list of Actions,
`stop(Reason)`, `stop(Reason, D)`, or `stop_and_reply(Reason, Replies)`
with an optional D.

The actions are `reply(From, Reply)`; `postpone`, which keeps the event
until the state changes and then retries it; `next_event(Type,
Content)`, which handles an event before any message; and three
timeouts, `state_timeout(T, Content)`, cancelled by a state change,
`timeout(T, Content)`, cancelled by any event, and `timeout(Name, T,
Content)`, until set again. A T of `infinite` cancels that timeout, and
a timeout that is due is handled before any message still waiting. An
enter event cannot change the state, postpone, or add events.

	gen_statem_start/3,4	# gen_statem_start(:callable,+term,-integer[,+opts])
	gen_statem_call/3,4		# gen_statem_call(+integer,+request,?reply[,+timeout])
	gen_statem_cast/2		# gen_statem_cast(+integer,+term)
	gen_statem_reply/2		# gen_statem_reply(+from,+reply)
	gen_statem_stop/1,3		# gen_statem_stop(+integer[,+reason,+timeout])
	gen_statem/2			# gen_statem(:callable,+term)

Starting, stopping, a handler that throws or fails, a parent's exit and
a supervisor's children are as for `library(gen_server)`, and so is
*timeout(T)* for a start, which raises `timeout_error(gen_statem_start,
Pid)`. A start returns once `init` has given its result, before the
enter event or the events and timeouts it sets off.

```prolog
:- use_module(library(gen_statem)).

door(init(Code, ok(locked, Code))).
door(event(cast, code(C), locked, C, next_state(open, C, [state_timeout(5, lock)]))) :- !.
door(event(cast, code(_), _, _, keep_state_and_data)).
door(event(state_timeout, lock, open, C, next_state(locked, C))).
door(event(call(From), state, S, _, keep_state_and_data([reply(From, S)]))).

:- gen_statem_start(door, 1234, P), gen_statem_cast(P, code(1234)), gen_statem_call(P, state, S), writeln(S), gen_statem_stop(P).
```

Nodes: library(actors/webnodes)
-------------------------------

`library(actors/webnodes)` joins tpl processes into a cluster, as
Erlang's distribution does, over WebSockets. It needs threads: without
them, as in WASM and Cosmopolitan builds, `node_start/1` raises
`resource_error(threads)`. Each node listens at a `ws://` or `wss://`
URL, its name, and dials a peer the first time something goes there.
Once a node has started, every Pid is `Id@Node`, and `Name@Node` names
an actor registered on another node; `@` is an operator in each module
that imports the library. Either is taken by sends, links, monitors,
exits, `actor_call/3,4` and `actor_send_after/4`, and `Name@Node` by
`actor_whereis/2`, so these work across nodes as within one.
`actor_alive/1`, `actor_property/2`, `actor_register/2`,
`actor_recv/2`'s *from(Pid)*, `pg_join/2,3` and `pg_leave/2` take only
this node's actors, and raise `domain_error(local_actor, Pid)` for
another's.

A link, monitor or call to a node that can't be reached, or whose
connection goes, gives `noconnection`: a linked actor gets that exit
signal, a monitor `down(Ref, Pid, noconnection)`, and a call raises
`actor_error(Pid, noconnection)`. A send to such a node is dropped, as
one to an actor that has ended is. Each of these dials a node not yet
connected and waits for the handshake: a refused connection fails at
once, but a node that takes the connection and doesn't answer holds the
caller up to 10 s, or an `actor_call/3,4` up to its timeout if that is
shorter, which then raises `timeout_error(actor_call, Pid)`.

	node_start/1			# node_start(+opts)
	node_stop/0				# node_stop
	node_self/1				# node_self(-url)
	nodes/1					# nodes(-list)
	node_connect/1			# node_connect(+url)
	node_disconnect/1		# node_disconnect(+url)
	node_monitor/1			# node_monitor(+url)
	node_demonitor/1		# node_demonitor(+url)
	monitor_nodes/1			# monitor_nodes(+boolean)
	pg_join/2,3				# pg_join(+group,+pid[,+card])
	pg_leave/2				# pg_leave(+group,+pid)
	pg_members/2			# pg_members(+group,-list)
	pg_groups/1				# pg_groups(-list)
	node_code/1				# :- node_code(+module)

`node_start/1` returns once the node listens. The first one must come
before any actor is spawned, as Pids handed out earlier are plain
integers, and one after raises `permission_error(create, node, Name)`,
so start it before anything that spawns actors loads or runs.
*name(URL)* is the URL peers dial, made from the host name, *port(P)*
and *path(P)* if not given. *port(P)* is the port the node listens on,
needed unless the name writes one, and *path(P)* the path it listens at,
the name's path unless given, or `/node`. A node takes a dial only to
its name, its *alias(URLs)*, `localhost` and `127.0.0.1`, and a peer
that dialled an alias still knows the node by the name: the Pids it is
given name it, so after a drop a send to one of them dials the name. So
behind NAT, port forwarding or a proxy, give the URL peers dial as the
name, the port the node listens on as *port(P)*, and its path as
*path(P)* if that differs. *tick(Secs)*, 60 unless given, is how long a
connection may be silent before it is taken as down, a tick going every
quarter of that; each side waits the longer of its own and its peer's,
so give every node the same. *max_message_size(Bytes)*, 16 MB unless
given, is the largest message the node takes. *seeds(URLs)* are dialled
once `node_start/1` has returned, each tried five times a second apart
and then left, and each seed that trusts the node, and that the node
trusts, gives the nodes it is connected to, which are dialled too, so
nodes that share seeds form a full mesh. `node_stop/0` closes the
connections and stops listening. A node may start again, its actors
alive, under the same name only; another raises
`permission_error(modify, node, Name)`.

One of *cookie(C)* or *peers(...)* must be given. *cookie(C)* is a key
every peer shares and is trusted under. *peers([peer(Pattern, Cookie,
Level), ...])* gives each peer a key and a level by its name instead,
from the first Pattern that matches; with *cookie(C)* too, that is the
key of any other peer, trusted, and without, any other is refused. A
Pattern is a URL, or text with `*` for any run of characters, matched
against the peer's name normalised: scheme and host in lower case and
the port always written. So a URL with no port means port 80 or 443, and
a pattern for any port needs `:*`, as in `'ws://10.0.0.*:*/node'`. A
peer that no Pattern matches is refused as one with a wrong key is.

Each side proves it holds the key with an HMAC over a challenge that
names the URL dialled, so the key never goes on the wire. The messages
after that aren't protected, so `ws://` suits a trusted network only,
and `wss://` the rest. *ssl(SSL)* serves `wss://`, taking what
`http_server/2` takes. A node dialling `wss://` checks the far node's
certificate against OpenSSL's default store, so for a private CA set
`SSL_CERT_FILE` in every node's environment, and the certificate must
name the host or address in the URL. With *peers(...)*, plain `ws://` is
used only with a loopback host or one *ws_hosts(Patterns)* names, each a
host with `*`, as in `'192.168.1.*'`, both to dial and to accept; the
accepting side matches the peer's IP address, so give addresses, not
host names.

A *trusted* peer may do anything, as in Erlang. A peer
*restricted(Opts)* may send to, call, monitor and look up only the
registered *names(Names)*, and send to and monitor the actors it
spawned. It may spawn only *entry_points(PIs)*, each `Name/Arity` in
user or `M:Name/Arity`, with no spawn options but *link(true)*,
*monitor(Ref)* and *trap_exit(true)*, and at most *max_spawns(N)* of its
spawns alive, 16 unless given. A refused spawn raises
`permission_error(spawn, entry_point, PI)`, `permission_error(spawn,
option, O)` or `resource_error(max_spawns)` on the caller. It may start
at most *max_rate(R)* terms a second on its connection, in bursts of up
to R, 100 unless given, and a term past that is dropped unanswered, so a
spawn or a lookup from it waits. It may not start a link, or send exits,
kills or code. As it can send only to those names and actors, it can't
answer a Pid this node hands it: its reply to an `actor_call/3,4` from
this node is dropped, and the call times out. Nor may it send what would
pass for the library's own messages, which are dropped: a reply, or a
`down/3` under a ref, but to an actor whose call or monitor is on one of
its own actors; a call whose reply would go to an actor not its own, or
to none, which would end a server as it replied;
`exit(Pid, Why)`, as a trapping actor takes an exit signal; or any other
term named with `$`, as `gen_server_stop/1`'s. An error it answers to a
spawn, a lookup or code is raised on the caller only if `catch/3` can
take it, so not an abort; any other answer is taken as none.

A peer *sandboxed(Opts)* may do what a restricted one may, with the same
options, and may also spawn any goal that `safe_goal/1` of
`library(sandbox)` passes, refused with that check's error, such as
`permission_error(call, sandboxed, halt)`. An unqualified goal runs in a
module of its entry's own, `'$sandbox_I'` for the I-th entry of
*peers(...)*, whose `assert/1`, `retract/1` and `clause/2` see only its
own predicates, and one of a module the peer sent runs in that module,
kept apart the same way. Neither may call into another module but those
its entry may send, the builtins, and a library that keeps no dynamic
predicate, called qualified, as `lists:member(X, L)`. A call into the
node's own modules, another sandbox's, or a library holding the node's
state, as `library(actors/webnodes)` and `library(http/http_dispatch)`
do, or to `freeze/2` or `when/2`, whose goal would run wherever its
variable is bound, the node's own code included, outside the limits
below, raises `permission_error(call, sandboxed, M:G)`, when checked and
when a goal built as the actor runs is called; so it reaches the node's
code only through an entry point. Every actor of a sandbox, entry points
included, runs on a thread of the entry's own and ends, whatever it
catches, past *budget(N)* inferences on any one message it takes,
10,000,000 unless given, with reason `inference_limit_exceeded`, or past
*memory(Bytes)*, 64 MB unless given, with reason
`resource_error(stack)`. Each may reach by Pid only actors of its own
sandbox, by name only the *names(Names)*, to send to, call or monitor,
but not `'$pg'`, which is on a list for the peer's own group actor, and
on another node only a connected peer of its entry; anything else
raises `permission_error(access, actor, P)`. By name it may not send
what a restricted peer may not, which raises `permission_error(send,
message, Msg)`. Its own spawns make task
actors here, counted under the peer's *max_spawns(N)*, with a restricted
peer's options only. The peer may send with a spawn's *code(Modules)*
the modules *modules(Names)* lists, none unless given, and
`node_start/1` refuses a name on two sandboxed entries' lists with
`permission_error(share, module, M)`. A sent module loads through
`safe_load/2`; its directives may declare predicates and operators, set
the flags the check allows, and load libraries and the modules on that
list held here, but run no goal: a spawn needing a text with a goal
directive or `initialization/1` raises `permission_error(execute,
sandboxed_directive, (:- D))`. The budget counts bigint arithmetic's
work and password hashing's iterations, but any other builtin as one
inference however long it runs. The memory limit counts what an actor
allocates, strings, bigints, facts and messages included, till they are
freed, but not once it has ended what it left behind, and its timers end
with it. *max_rate(R)* counts what the peer sends, not what its sandbox's
actors send. And a peer that stops reading its connection isn't cut
off: a send to it waits on the socket, and answers to it queue without
limit. So a peer trusted with nothing belongs on a node of its own, in
a process with OS limits.

`actor_spawn/3` with *node(URL)* starts the actor on that node, its
goal's code already loaded there or sent with *code(Modules)*, a module
or a list. A module goes only if its file has the directive
`node_code(Module)`, after `use_module(library(actors/webnodes))`. It
goes once, by hash, with the modules it loads other than libraries, and
the far node loads them before the spawn. Each of those must have its
own `node_code/1` and be loaded by its module's name, as
`use_module(helper)`, or the spawn raises `existence_error(node_code,
Spec)` before anything is sent. A node takes code only from a peer it
trusts, or from a sandboxed peer the modules its list names. It holds
one version of a module till its process restarts: another raises
`permission_error(modify, module, M)`. A message larger than the far
node's limit raises `resource_error(max_message_size)`, and a cyclic one
`type_error(acyclic_term, T)`, before anything is sent. A node that
can't be reached, or that refuses the handshake for a wrong key, a host
not allowed plain `ws://` or a certificate not trusted, raises
`existence_error(node, Node)` from `node_connect/1`, a remote spawn and
a remote `actor_whereis/2`; the last two also raise it if the node goes
down before it answers. Only `node_connect/1` says why, in its error's
context, so use it to find out.

Process groups are Erlang's `pg`. `pg_join(Group, Pid, Card)` puts an
actor of this node in Group, any ground term, with a Card saying what it
offers, `[]` for `pg_join/2`. Joining again replaces the Card, where
Erlang's `pg` would count the joins, one `pg_leave/2` takes it out, and
an actor that ends leaves its groups. `pg_members/2` gives `Pid-Card`
pairs in standard order, this node's and those of the nodes it is
connected to, and `pg_groups/1` the groups any of them has. Groups are
eventually consistent: a node sends a peer all its members as their
connection comes up, then each join and leave, and drops a node's
members as it goes down. So a node sees only the members of nodes it is
connected to: connect them first, with `node_connect/1`, any send, or
*seeds(URLs)*. Members go to trusted peers, and to restricted or
sandboxed peers whose *names(...)* list `'$pg'`; without it neither side
sees the other's.

`monitor_nodes(true)` sends the caller `nodeup(Node)` and
`nodedown(Node)`, Node the peer's own name, for each connection that
comes up or goes from then on, till `monitor_nodes(false)`; `nodes/1`
lists those up already. `node_monitor(URL)` connects if need be and
sends the caller one `nodedown(URL)`, URL as given, when that connection
goes, or at once if it can't be made, and `node_demonitor/1` takes it
back. `node_disconnect/1` closes a connection, and `node_self/1` gives
this node's name. `library(a2a)` can put a group's members behind one
A2A endpoint, or make each member's card a tool for a model; see
*a2a_serve/3* above.

```prolog
% adder.pl, on one node
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).

adder :- actor_recv('$call'(From, add(X, Y))), Z is X + Y, actor_reply(From, Z), adder.

:- initialization((node_start([name('ws://127.0.0.1:3060/node'), cookie(secret)]),
	actor_spawn(adder, _, [name(adder), thread(true)]))).
```

```prolog
% On another node, in a second process:
?- use_module(library(actors)), use_module(library(actors/webnodes)).
?- node_start([name('ws://127.0.0.1:3061/node'), cookie(secret)]).
?- actor_call(adder@'ws://127.0.0.1:3060/node', add(1, 2), Z).
Z = 3.
```

Across machines, start the first node under an address the second can
dial, and call `adder@` that URL. `samples/nodes` runs a planner, a
writer and a checker as three nodes on one machine, with a supervisor,
a node killed and code sent to another: `tpl -q samples/nodes/demo.pl`. See
[docs/web-actors.md](docs/web-actors.md) for the design: the wire, the
handshake, trust, groups and code on other nodes.

Concurrent Futures
==================

Inspired by [Tau-Prolog](http://tau-prolog.org/documentation#concurrent)
concurrent futures. Uses co-operative tasks.

	future/3          # Make a Future from a Prolog goal.
	future_all/2      # Make a Future that resolves to a list of the results of an input list of futures.
	future_any/2      # Make a Future that resolves as soon as any of the futures in a list succeeds.
	future_cancel/1   # Cancel unfinished future.
	future_done/1     # Check if a future finished.
	await/2           # Wait for a Future.

If the goal of a future throws, `await/2` throws the same term, as in
Tau-Prolog, and if the goal fails or the future was cancelled, `await/2`
fails. For `future_all/2` it is the first in the list that threw; for
`future_any/2` a throw counts only if none of them succeeded.

For example:

```prolog
	:- use_module(library(concurrent)).
	:- use_module(library(http)).

	test :-
		future(Status1, geturl("www.google.com", Status1), F1),
		future(Status2, geturl("www.bing.com", Status2), F2),
		future(Status3, geturl("www.duckduckgo.com", Status3), F3),
		future_all([F1,F2,F3], F),
		await(F, StatusCodes),
		C = StatusCodes.
```

See `samples/test_concurrent.pl`.


Engines
=======

Inspired by [*SWI-Prolog*](https://www.swi-prolog.org/pldoc/man?section=engine-predicates)
engines. Uses co-operative tasks. As in SWI, an engine has global
variables of its own, starting with none, and `engine_destroy/1` runs
the `setup_call_cleanup/3` cleanups its goal left open, as a cut would.

	engine_create/[3,4]
	engine_next/2
	engine_yield/1
	engine_post/[2,3]
	engine_fetch/1
	engine_self/1
	is_engine/1
	current_engine/1
	engine_destroy/1

For example:
```
	✗ cat find.pl
	find_at_most(N, Template, Goal, List) :-
		engine_create(Template, Goal, Engine),
		collect_at_most(N, Engine, List0),
		engine_destroy(Engine),
		List = List0.

	collect_at_most(N, Engine, [X| Xs]) :-
		N > 0,
		engine_next(Engine, X),
		!,
		M is N - 1,
		collect_at_most(M, Engine, Xs).
	collect_at_most(_, _, []).
	✗ tpl -q find.pl
	?- find_at_most(5, I, between(1,1000,I), Sols).
	   Sols = [1,2,3,4,5].
	?- ^D%
```

Embedding in C
==============

A normal `make` builds `libtrealla.a` alongside `tpl`, from every object
except the one carrying `main()`. Link against it and include
`src/trealla.h`; `make install` installs both.

	#include "trealla.h"

	prolog *pl = pl_create();
	set_dump_vars(pl, 0);			// don't also print answers
	pl_consult(pl, "facts.pl");

	pl_sub_query *q = NULL;
	pl_query(pl, "likes(john, X)", &q, 0);

	if (get_status(pl)) {			// was there a first solution?
		do {
			pl_term *x = pl_binding(q, "X");
			printf("%s\n", pl_atom_text(x));
		} while (pl_redo(q));
	}

	pl_destroy(pl);

The return value of `pl_eval` and `pl_query` says only that no *error*
occurred. Success or failure is `get_status()`, errors are `get_error()`:

| Call | Returns | Success/failure |
|---|---|---|
| `pl_eval` | `!error` | `get_status()` |
| `pl_query` | `!error` | `get_status()` — whether a first solution was found |
| `pl_redo` | another solution exists | destroys the query itself on false |
| `pl_done` | released | only on a query `pl_redo` has not exhausted |

Answers can be inspected rather than printed. A `pl_term` is a view onto
part of the current answer, owned by the query and valid until the next
`pl_redo()` or `pl_done()`:

| Call | |
|---|---|
| `pl_num_bindings/pl_binding_name/pl_binding_value` | enumerate the goal's variables |
| `pl_binding(q, "X")` | the value bound to a named variable, or NULL if unbound |
| `pl_term_type` | `PL_TYPE_VAR`, `_INTEGER`, `_FLOAT`, `_ATOM`, `_STRING`, `_COMPOUND` |
| `pl_atom_text`, `pl_atom_len` | an atom or string |
| `pl_get_int64`, `pl_get_float` | false if it does not fit — integers are unbounded |
| `pl_term_text` | canonical text of any term, caller frees — this is how a bignum is read |
| `pl_functor`, `pl_arity`, `pl_arg` | walking a compound |

`pl_query` prints each answer the way the toplevel does, which an
embedder reading them itself will not want: `set_dump_vars(pl, 0)` turns
that off. It is on by default, so existing hosts are unaffected.

`samples/embed.c` is a worked example and a smoke test: it links exactly
the way an embedder would, and `make misc` runs it.


Python interface (Janus)
========================

`library(janus)` presents the Janus interface that SWI-Prolog and XSB
have agreed on. It is **not** in a default build and a stock `make`
references Python in no form at all — no header, no library, no embedded
module. Build it explicitly:

	make janus

libpython is then found by `dlopen` at run time, so nothing about the
build depends on Python being installed. Set `PROLOG_PYTHON_LIB` to
override the search.

	:- use_module(library(janus)).

	?- py_call(math:factorial(30), X).
	   X = 265252859812191058636308480000000

	?- py_func(builtins, sorted([3,1,2], reverse = @true), X).
	   X = [3,2,1]

	?- forall(py_iter(builtins:range(4), X), (write(X), nl)).

Values are translated both ways: integers (unbounded, both sides),
floats, atoms as `str`, lists, `-/N` compounds as tuples, `{k:v}` as
dicts, `py_set/1` as sets, rationals as `fractions.Fraction`, and
`@true`/`@false`/`@none`. Anything else becomes an opaque handle
released with `py_free/1`.

Implemented: `py_call/2,3`, `py_func/3,4`, `py_dot/3,4`, `py_iter/2,3`,
`py_setattr/3`, `py_free/1`, `py_is_object/1`, `py_add_lib_dir/1,2`,
`py_lib_dirs/1`, `keys/2`, `key/2`, `values/3`, `items/2`, plus the XSB
spellings `add_py_lib_dir/1`, `obj_dir/2`, `obj_dict/2`, `value/3`,
`janus_python_version/1`, `py_next/2`, and `py_version/0`, `py_type/2`,
`py_pp/1`.

Translation follows subclasses, so a `fractions.Fraction`, a
`collections.Counter` and a namedtuple all arrive as the right Prolog
term without being named anywhere. What a library declares is up to the
library, though, and numpy is not consistent with itself: `np.float64`
and `np.str_` are subclasses of `float` and `str` and cross cleanly,
while `np.int64`, `np.bool_` and `ndarray` are not subclasses of
anything and arrive as opaque handles. Call `.item()` on a scalar and
`.tolist()` on an array at the boundary:

	?- py_call(numpy:mean([1,2,3]), M).       % a float
	   M = 2.0
	?- py_call(numpy:sum([1,2,3]), S).        % np.int64 - a handle
	   S = '$py_obj'(...)
	?- py_call(numpy:sum([1,2,3]), H), py_dot(H, item(), S), py_free(H).
	   S = 6

A zero-argument method call is written `f()` in both reference systems.
ISO has no such term, so it is off by default and enabled per file:

	:- set_prolog_flag(empty_args, true).

	?- py_call(builtins:dict(), X).
	   X = {}

With the flag set, `f()` reads as the ordinary compound `'()'(f)` and
writes back as `f()`. Without it, write `'()'(f)` directly.

`make janus-test` runs the acceptance suite. See `docs/janus-design.md`.

The other direction — calling Prolog from Python — is a CPython extension
module built separately. It is the only part of the project that needs
Python *headers* rather than a libpython to `dlopen`:

	make janus-py

That produces `janus_trealla.so`, which links `libtrealla.a`:

	import janus_trealla as janus

	janus.consult("facts.pl")

	janus.query_once("X is 6*7")         # {'X': 42, 'truth': True}
	janus.query_once("fail")             # {'truth': False}

	for answer in janus.query("member(X, [a,b,c])"):
	    print(answer["X"])               # a b c

	# values go in as bindings, not as text spliced into the goal
	janus.query_once("Y is X*2", {"X": 21})          # {'X': 21, 'Y': 42, ...}

	# apply appends the output as the last argument
	list(janus.apply("user", "between", 1, 6))       # [1, 2, 3, 4, 5, 6]
	janus.apply_once("user", "atom_length", "abc")   # 3, the first only
	janus.apply_once("user", "between", 3, 2, fail=0)    # 0: no solution

	with janus.query("between(1, 1000000, X)") as q:
	    first = next(iter(q))["X"]       # closing releases the query

Answers are read through the `pl_term` API above, not scraped from what
the engine prints, and the translation table runs in reverse: unbounded
integers, floats, atoms as `str`, lists, `-/N` as tuples, `{k:v}` as
dicts, `py_set/1` as sets, `@true`/`@false`/`@none`, and anything with no
Python counterpart as its canonical text. A goal that will not parse
raises `SyntaxError`, one that throws raises `RuntimeError`, and a goal
that merely fails is `{'truth': False}`. `apply_once` with no solution
returns its `fail=` value, and without one raises `RuntimeError`.

`inputs` takes the same types in the other direction, including integers
past CPython's 4300-digit limit on decimal conversion — those cross as
hex, in both directions.

`make janus-py-test` runs its acceptance suite.

`make janus-conformance` runs a port of the shared XSB/SWI compatibility
suite against that suite's own Python fixtures. It needs those fixtures,
which are not shipped here — set `JANUS_XSB_TESTS` to the `xsb_tests`
directory of SWI's swipy package, or it reports a skip.


Compile to standalone
=====================

```
	✗ cat samples/main.pl
```

```prolog
	:- initialization(main).

	main :-
			write('Hello, world!'), nl,
			halt.
```

```
	✗ make compile main=samples/main.pl
	✗ ./tpl
	Hello, world!
```

Compile to freestanding
=======================

An example freestanding image for a Raspberry Pi 4:

```
	✗ cat ports/rpi4/blink.pl

	% GPIO21 is physical pin 40 on the 40-pin header. Put a meter between pin 40
	% and any ground pin (39 is next door) and it should swing between roughly
	% 0 V and 3.3 V every two seconds. For an LED, wire it through a 330R-1k
	% resistor; the pin's drive is a few milliamps, not a lamp driver.
	%
	% blink/0 is last-call recursive, so this runs forever without growing the
	% stack. Nothing halts the board: pull the power when you are done.

	:- initialization(main).

	main :-
		gpio_mode(21, output),
		blink.

	blink :-
		gpio_write(21, 1),
		delay_ms(2000),
		gpio_write(21, 0),
		delay_ms(2000),
		blink.

	✗ make rpi4-app main=ports/rpi4/blink.pl
```


GPIO
====

Hosted Linux builds can drive GPIO pins through the character device:

```
	✗ make LINUX_GPIO=1
	✗ tpl -g "gpio_chip(N,L,C), write(L), nl, halt"
	pinctrl-bcm2711
```

The predicates match the Raspberry Pi 4 freestanding port's, so the same Prolog
runs bare metal or hosted. See the [GPIO notes](docs/gpio.md).


Uncaught errors
===============

An error nothing catches is printed as before, followed on *stderr* by the
calls it came through, as comments, so that everything printed can still be
read back as Prolog:

```console
	$ tpl -q shop.pl -g main,halt
	   error(type_error(evaluable,free/0),(*)/2).
	   % cost/2 at shop.pl:7
	   % maplist_/3 at library/lists:433
	   % bill/2 at shop.pl:11
	   % print_bill/2 at shop.pl:15
	   % main/0 at shop.pl:19
```

Each is a clause and the line it starts on, the one the error came from first.
Calls to one clause in a row are counted on one line, as in *(100 times)*, and
after ten lines *% ...* stands for the rest. A call that was its clause's last
goal takes that clause's place on the stack, so the caller isn't listed; a
*true* after it makes no difference. Nor are builtins, which the error's
context names. The error term doesn't change, and an error that is caught
prints nothing. One caught and thrown again with `throw/1` is listed from
there, but one that `setup_call_cleanup/3` or `call_with_time_limit/2` passes
on keeps its calls. Add *2>/dev/null* to leave them out.


Statistics
==========

`statistics/0` prints the query's counters and its garbage collections. `statistics/2` takes a key:

| Key | Value |
|---|---|
| `cputime` | CPU seconds used by the query, as a float |
| `runtime` | `[Total, SinceLast]` CPU milliseconds |
| `wall` | wall-clock time in milliseconds |
| `gctime` | seconds spent collecting garbage, as a float |
| `garbage_collection` | `[Count, Freed, Time, Left]`: collections, bytes freed, milliseconds taken, and bytes left in use after the last |
| `frames`, `choices`, `trails`, `slots` | how many are in use now |
| `heap` | the current position in the heap page |
| `max_frames`, `max_choices`, `max_trails`, `max_slots` | the most in use at once so far |
| `max_heap` | the most heap cells in use at once so far |
| `profile` | writes per-predicate counts as CSV to stderr, see below |


Garbage collection
==================

On by default. The collector works on the global heap, where a term is copied
when it is bound into an older variable. Without it, a deterministic loop that
never backtracks, such as a branch-and-bound search threading its best answer
through, keeps every term it ever built. A collection runs at a goal, once the
global heap has grown by a million cells or twice what survived the last one,
and reaches what was built since the newest choicepoint, attribute values
included. `garbage_collect/0`
asks for one at the next goal. `set_prolog_flag(gc, false)` or `tpl --nogc`
turns it off. `statistics/0` reports the query's collections, as
`statistics(garbage_collection, L)` and `statistics(gctime, T)` do. How it works
is in [docs/gc-design.md](docs/gc-design.md).


Profile
=======

Why did I put this here?

```console
	$ time tpl -q -g 'main,statistics(profile,_),halt' -f ~/trealla/samples/out.pl 2>out.csv
	$ head -1 out.csv >out_sorted.csv && tail -n+2 out.csv | sort -k 3 -t ',' -n -r >> out_sorted.csv
	$ cat out_sorted.csv
	#functor/arity,match_attempts,matched,tcos
	'member_/3',20505037,20036023,19362515
	'can_step/5',1149136,288705,189915
	'can_move/5',164848,98905,32873
	'strength/4',1074794,63382,31691
	'minus_one/2',1621942,1621942,0
	'make_move/6',1086892,1086892,0
	'member_/3',20709531,730369,0
	'member/2',673508,673508,0
	'occupied_by/4',673316,673316,0
	...
```
