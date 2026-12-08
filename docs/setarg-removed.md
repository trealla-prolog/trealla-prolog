# setarg/3 and nb_setarg/3: removed

nb_setarg/3 was removed on 2026-12-08, and a working setarg/3 prototype was dropped the same day. Both change a term in
place, which Trealla's term layout makes much more involved than it is in SWI. The machinery that took was out of all
proportion to what they're used for, so they were removed.

## Why in-place changes are hard here

- **Clause terms are shared.** `T = f(x)` in a clause body binds T to the clause's own cells. SWI builds a fresh f(x) on
  each call. Writing into the term therefore writes into the program, for every later call and every thread.
- **Arguments are laid out inline.** A compound's arguments sit in one flat block, so an argument can only be replaced
  by a single cell. An argument that is itself a compound can't be replaced without moving everything after it.
- **One term, many pointers.** Head unification and globalize() copy a pointer to the term, not a link to the caller's
  variable. The same term is then referred to from frame slots, global slots and other terms, and nothing records where.

## nb_setarg/3 (on main, now removed)

- **History:** added in May 2026 (302865e8) so findnsols/4's `count(N)` could be changed between chunks (#1026). It was
  widened to any atomic value in f13cd4b4 (v4.0.18).
- **How it worked:** it wrote one cell in place. It took atomic values only, held strings by count, copied mmap slices,
  and refused to overwrite an argument that was itself a compound.
- **Same-clause fix:** a clause calling it had its `=/2` goals swapped for `$unify_fresh` (e2ad4f05), which copied a
  written compound on each run, so `T = f(0), nb_setarg(1, T, 1)` in one clause worked.
- **Cross-clause bug:** with `q :- T = f(1), p(T).` and `p(T) :- nb_setarg(1, T, 9).`, the second call of q saw f(9).
  The write had gone into q's clause. Fixing that needs a copy kept off the global heap, which backtracking frees,
  plus a walk of all memory to repoint everything at the copy.
- **Users:** findnsols/4's count(N), samples/fireflies.pl, the site REPL's answer counter, and Logtalk's
  examples/bench/run.pl. The last two were cross-clause.
- **Replacements:** fireflies is now a tail recursion carrying its state, which the collector reclaims (it didn't when
  the sample was written), with an assoc for its table. The REPL uses call_nth/2 and a global variable. findnsols/4
  takes an integer count only.

## setarg/3 (prototype, not merged)

- **Where it was:** branch setarg-proto (1d8e8c6b), since deleted. It matched SWI on about 40 cases and was clean under
  ASan and collector stress.
- **Undo:** undo items on the newest choicepoint put back the argument, and any variable it repointed, on backtracking.
  The collector treated them as roots, since an older term could now point at younger memory.
- **Values:** a compound value was copied to the global heap and "boxed": one block per compound, with compound
  arguments as refs. Each later setarg then swapped a single cell and left the old structure whole, as SWI's pointers
  do.
- **Copy on first write:** a term in a clause, or one whose target argument was laid out inline, was copied on its first
  write. Every frame slot, global slot and heap cell was then scanned for references to it, or to a term containing it.
  Each one was repointed at its part of the copy, with undo.
- **Cost:** that scan is O(live memory) per term copied. It's fine for tests but quadratic for CHR, which builds a
  suspension term in one clause and setargs it in another.
- **Gaps:** tpl's b_setval copies the term, so b_getval doesn't see a later setarg (SWI's does). `setarg(1, T, T)`
  made no cycle.

CHR is the main thing in SWI that needs setarg/3, and porting it would also need mutable global terms. It wasn't
pursued.
