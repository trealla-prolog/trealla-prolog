% Run by user_stream_alias.sh with stdin piped in.

r(G) :- catch((G -> true ; (write(fails), nl)), error(E, _), (print(E), nl)).

main :-
	r(write(user, w)), r(nl(user)), r(writeq(user, 'Q')), r(print(user, p)), r(nl(user)),
	r(format(user, "f~w~n", [1])), r(tab(user, 2)), r(put_char(user, c)), r(nl(user)), r(flush_output(user)),
	r((current_output(S), set_output(user), write(via_set_output), nl, set_output(S))),
	r((read(user, T), write(read(T)), nl)),
	r((get_char(user, _), get_char(user, C), writeq(got(C)), nl)),
	r((current_input(I), set_input(user), get_char(D), set_input(I), writeq(via_set_input(D)), nl)),
	r(close(user)), r(is_stream(user)),
	r(write(nouser, x)),
	r((open('tmp_user_stream_alias.txt', write, F, [alias(user)]), writeq(user, to_file), write(user, '.'), nl(user), close(F),
	   open('tmp_user_stream_alias.txt', read, R), read_term(R, X, []), close(R), writeq(file_has(X)), nl)),
	r((set_prolog_flag(strict_iso, true), write(user, x))),
	set_prolog_flag(strict_iso, false).
