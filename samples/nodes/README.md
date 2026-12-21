# Web Actors: a planner, a writer and a checker

Three nodes on one machine, all Prolog, joined by `library(actors/webnodes)`.
A planner schedules the building of a garden shed with `clpz`. A writer drafts
a one-line notice for each task, and a checker parses each draft with a
grammar and refuses what doesn't match the plan. The writer runs under a
supervisor, and when its node is killed, the work moves to another node.

*Claude (Anthropic's Claude Opus 5.5, working in Claude Code) wrote this
sample, from the demo that docs/web-actors.md proposed. The maintainer asked
that it need nothing installed.*

| File | What it does |
|---|---|
| `planner.pl` | Schedules the tasks for a crew of two with `cumulative/2`, then has each task's notice drafted and checked, sending a refused draft back with the reason. |
| `writer.pl` | The writer actor under a supervisor, in the group `writers`. It drafts through `library(llm)` when `LLM_BASE_URL` is set, and otherwise with a drafter in Prolog that makes the mistakes a small model makes. A draft that isn't one line crashes it. |
| `checker.pl` | The checker actor: a DCG for the notice, and checks of its days, its length and that it names the job. |
| `demo.pl` | Runs the lot from one command: the checker's and the writer's nodes as processes of their own, the planner here, and the writer's node killed after three notices. |

Run it:

	tpl -q demo.pl

The nodes listen on ports 3060 to 3062 of 127.0.0.1. To use other ports, give
the first, and the next two are used too:

	tpl -q demo.pl -- 4060

It takes about ten seconds and needs nothing but `tpl`: no language model, no
network beyond the machine, no foreign library. It needs threads, so not the
WASM or Cosmopolitan builds. Each run makes a new cookie, which it passes to
the other nodes on their command lines.

What it shows:

- **Prolog checks what a model proposes.** The checker refuses a notice whose days, length or wording don't fit the plan, and the planner sends the reason back to the writer.
- **Let it crash.** A draft that isn't one line crashes the writer. Its supervisor starts it again, and the planner asks again.
- **A node going down.** The writer's node is killed with signal 9 while it drafts. The planner's call gets `noconnection`, and the writer's group membership goes with the node.
- **Code on another node.** With no writer left, the planner spawns one on the checker's node. That node has never loaded `writer.pl`, so the spawn's `code(writer)` sends it, by hash.

Offline, each draft is chosen at random, seeded by the task and the try, so the
same run comes out each time. Part of what it prints:

	The notices, drafted by a writer and checked by the checker:
	  ground     the writer crashed on a draft that wasn't one line; its supervisor restarts it
	  ground     "Days 2-3: two of you will level the ground." refused: it says Days 2-3, the plan has Days 1-2
	  ground     "Days 1-2: two of you level the ground, weather permitting." from ws://127.0.0.1:3062/node, accepted
	  materials  "Day 3: one of you will buy the materials." from ws://127.0.0.1:3062/node, accepted
	  floor      "Days 4-5: two of you will lay the floor." from ws://127.0.0.1:3062/node, accepted
	  -- the writer's node, process 60058, is killed as the next notice is drafted --
	  frame      the writer's node is down (noconnection)
	  frame      no writer left: starting one on ws://127.0.0.1:3061/node, sending it the code
	  frame      "Days 6-8: two of you will raise the wall frames, and should check every measurement twice before anything is fixed for good." refused: it has 20 words after the days, and 14 is the most
	  frame      "Days 6-8: two of you will raise the wall frames." from ws://127.0.0.1:3061/node, accepted
	  roof       "two of you will put on the roof on Days 9-10." refused: it must be one sentence of words that starts "Days 9-10:" and ends with a full stop
	  ...

## With a language model

Point `LLM_BASE_URL` at any OpenAI-style server, and set `LLM_MODEL` if the
server needs a model name:

	LLM_BASE_URL=http://127.0.0.1:8080/v1 tpl -q demo.pl

That is llama.cpp's `llama-server`. Ollama is at
`http://127.0.0.1:11434/v1`, and LM Studio's server at
`http://127.0.0.1:1234/v1`. The writer's nodes inherit the setting, and each
refusal goes back to the model with its reason, as in the run above.

## By hand, one node a terminal

	tpl -q checker.pl -g "checker:start('ws://127.0.0.1:3061/node', secret)"
	tpl -q writer.pl -g "writer:start('ws://127.0.0.1:3062/node', secret)"
	tpl -q planner.pl -g "planner:start('ws://127.0.0.1:3060/node', secret, 'ws://127.0.0.1:3061/node', ['ws://127.0.0.1:3062/node']),halt"

Start more writers on other ports and list them all in the planner's last
argument. Kill a writer's terminal while the planner drafts, and the planner
uses another writer, or starts one on the checker's node. Use a cookie of your
own rather than `secret`, and `wss://` with `peers(...)` anywhere the nodes
aren't on one trusted machine (see the README's *Nodes* section).
