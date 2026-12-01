:- module(cmi_m, [cmi_hello/0, cmi_shadow/0]).

cmi_hello :- write(hello_from_cmi_m), nl.
cmi_shadow :- write(shadow_from_cmi_m), nl.
