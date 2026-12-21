# Sourced by the test runners. --strip-trailing-cr is for Windows output, and OpenBSD's diff does not have it (#1212).

if diff -a --strip-trailing-cr /dev/null /dev/null >/dev/null 2>&1
then
	DIFF="diff -a --strip-trailing-cr"
else
	DIFF="diff -a"
fi
