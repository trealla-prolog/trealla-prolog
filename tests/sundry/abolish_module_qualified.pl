% abolish(M:Name/Arity) skipped M and abolished the calling module's predicate instead, and abolish(_:foo/1) or
% abolish(1:foo/1) succeeded. Now M is the module abolished in, checked as assertz/1 checks it.

:- initialization(main).

t(G) :- catch((G, R = ok), error(E, _), R = E), writeq(R), nl.

has(G) :- (catch(G, _, fail) -> writeq(G) ; write(none)), nl.

main :-
	assertz(foo(1)), assertz(m:foo(2)),
	t(abolish(m:foo/1)),
	has(foo(_)), has(m:foo(_)),
	assertz(m:bar(3)),
	t(abolish(m:m:bar/1)),
	has(m:bar(_)),
	t(abolish(_:foo/1)),
	t(abolish(1:foo/1)),
	t(abolish(m:_)),
	t(abolish(nomod:foo/1)),
	(current_module(nomod) -> writeln(made) ; writeln(not_made)),
	t(abolish(user:foo/1)),
	has(foo(_)),
	t(abolish(m:foo/a)).
