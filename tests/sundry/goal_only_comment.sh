#!/bin/sh

# A -g goal that is only a comment ran nothing and returned a flag never set, so -g '% x' failed or not by chance.
# As /* c */ already was, and as in SWI and Scryer, it is a syntax error; a comment after a goal is still fine.

TPL=${TPL:-./tpl}

"$TPL" -q -g '% x' -g halt 2>/dev/null; echo "line_comment: $?"
"$TPL" -q -g '/* c */' -g halt 2>/dev/null; echo "block_comment: $?"
"$TPL" -q -g 'true. % x' -g halt; echo "trailing_comment: $?"
"$TPL" -q -g 'write(ran), nl' -g halt; echo "goal: $?"
