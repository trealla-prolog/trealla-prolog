% access_file/2 tested for mode exist, yet raised domain_error(mode, exist) before it got there. As in SWI, exist
% asks whether the file is there, of any kind, and search whether it is a directory that can be searched.

:- initialization(main).

t(F, M) :- catch((access_file(F, M) -> R = yes ; R = no), error(E, _), R = E), writeq(M-R), nl.

main :-
	F = 'tmp_access_file_exist.txt', D = 'tmp_access_file_exist_dir',
	open(F, write, W), close(W),
	catch(make_directory(D), _, true),
	t(F, exist), t(D, exist), t(nosuch_access_file_zz, exist),
	t(F, search), t(D, search), t(nosuch_access_file_zz, search),
	t(F, read), t(F, bad),
	delete_file(F), delete_directory(D).
