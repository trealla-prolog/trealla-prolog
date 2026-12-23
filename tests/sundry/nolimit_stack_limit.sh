#!/bin/sh

# --nolimit, documented as no memory limit, left the stack_limit flag at its default. A limit set after it still holds.

TPL=${TPL:-./tpl}

$TPL -q -f --nolimit -g "current_prolog_flag(stack_limit,N),write(N),nl,halt" </dev/null 2>&1
$TPL -q -f --nolimit -g "set_prolog_flag(stack_limit,8000000),X=(true,call(X)),catch(X,error(E,_),true),write(E),nl,halt" </dev/null 2>&1
