% A :- [File] directive in a source file loads, relative to that file, as in SWI; it was refused (#615). LPTP's all.pl uses it.

:- initialization(main).
:- ['load_list_directive/lld_a.pl'].

main :-
	( catch(a, _, fail) -> write(a_loaded) ; write(a_missing) ), nl,
	( catch(b, _, fail) -> write(b_loaded) ; write(b_missing) ), nl,
	( catch(c, _, fail) -> write(c_loaded) ; write(c_missing) ), nl.
