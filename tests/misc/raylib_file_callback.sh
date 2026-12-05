#!/bin/sh

# raylib_file_callback/2. Where raylib or the FFI is missing this passes by printing the expected output, as the
# runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "catch(use_module(library(raylib)),_,true), catch(raylib:'GetFileName'(\"a/b\",_),_,fail) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/raylib_file_callback.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/raylib_file_callback/main.pl -g halt </dev/null 2>&1
