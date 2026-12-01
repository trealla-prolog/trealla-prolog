# A tiny GPT in Prolog

The steps behind a large language model, small enough to read: a grammar writes
the training stories, byte pair encoding turns them into tokens, a one-file
transformer learns to continue them, and the same grammar judges what it writes.

*Claude (Anthropic's Claude Opus 5.5, working in Claude Code) wrote this
sample: the code, the training run and the weights. The maintainer picked the
idea, ruled out Python, and asked for the pure-Prolog fallback.*

| File | What it does |
|---|---|
| `grammar.pl` | A toy English grammar as a DCG. Run forwards it writes random stories; run on the model's output it says which sentences parse. |
| `bpe.pl` | Byte pair encoding: learn merges from text, replay them to tokenize. |
| `prepare.pl` | Writes 4000 stories, learns 120 merges, and saves `tokenizer.pl` and `data.pl`. |
| `model.pl` | The transformer on lists of floats: attention, layer norm, MLP, the backward pass and Adam. |
| `train.pl` | Trains on `data.pl` and saves `weights.pl`. |
| `gpt.pl` | Loads the weights, continues a prompt with nucleus sampling, and judges the result. |

`tokenizer.pl` and `weights.pl` are included, so `gpt.pl` runs straight away:

	tpl gpt.pl -g demo,halt
	tpl gpt.pl -g 'tokens("the sleepy foxes chase two mice"),halt'
	tpl gpt.pl -g 'story("two red birds"),halt'
	tpl gpt.pl -g 'evaluate(100),halt'

Part of what the demo prints:

	BPE tokens: [' the',' sleepy',' foxes',' cha',se,' two',' mice','.']

	 two dogs are sleepy. every small child follows the happy foxes behind two sleepy children.
	2 of 2 sentences grammatical

	50 stories at temperature 0.8, top-p 0.9:
	84 sentences, 84 grammatical (100.0%)
	62 of the grammatical ones never appear in the training stories

	50 stories at temperature 1.5, top-p 1.0:
	110 sentences, 92 grammatical (83.6%)
	  not grammatical: every small cat dog sleeps
	  not grammatical: many cat sleeps near a happy foxes

To retrain from scratch:

	tpl prepare.pl -g halt
	tpl train.pl -g halt

Matrix products go to `cblas_dgemm` through the FFI when `libgslcblas` is
installed (it comes with GSL), and stay in Prolog otherwise; `model.pl`
chooses with `:- if` at load time. Everything else, including the gradients,
is Prolog. To run without BLAS anyway:

	GPT_NO_BLAS=1 tpl gpt.pl -g demo,halt

Training splits each batch over four threads. With BLAS it takes about ten
minutes on an M-series Mac, and roughly five times as long without.
