:- module(rc_mod, [rc_exported/1]).
:- multifile(user:rc_hook/1).
rc_exported(1).
user:rc_hook(mod).
rc_m:rc_from_mod(1).
