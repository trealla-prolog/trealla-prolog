% Consulting a module file gives the loader its exports, as in SWI and Scryer, but not over a local definition.
% ensure_loaded/1 also works as a goal, reading a file only once, and consult(M:File) loads into M.

:- initialization(main).
:- ensure_loaded('consult_module_imports/cmi_e').

cmi_shadow :- write(local_shadow), nl.

main :-
	cmi_e,
	consult('consult_module_imports/cmi_m'),
	cmi_hello,
	cmi_shadow,
	ensure_loaded('consult_module_imports/cmi_g'),
	cmi_g,
	ensure_loaded('consult_module_imports/cmi_plain'),
	ensure_loaded('consult_module_imports/cmi_plain'),
	ensure_loaded(['consult_module_imports/cmi_plain']),
	cmi_x(X), write(cmi_x(X)), nl,
	ensure_loaded([]),
	ensure_loaded(library(lists)),
	catch(ensure_loaded(_), error(E1, _), true), write(E1), nl,
	catch(ensure_loaded(1), error(E2, _), true), write(E2), nl,
	catch(ensure_loaded('consult_module_imports/none'), error(existence_error(K, _), _), true), write(K), nl,
	consult(cmi_foo:'consult_module_imports/cmi_f'),
	cmi_foo:cmi_f,
	( catch(cmi_f, _, fail) -> write(leaked_into_user) ; write(not_in_user) ), nl.
