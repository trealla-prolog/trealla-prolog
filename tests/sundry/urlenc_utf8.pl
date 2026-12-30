% Where the C library calls a byte over 0x7F a letter, as in a macOS UTF-8 locale, urlenc/3 left it as it was, so %C3%A9
% came out as a broken é, and a URI's scheme could hold one. What is a letter there is ASCII, whatever the locale.

:- initialization(main).
:- use_module(library(uri)).

t(G, X) :- ( catch(G, error(E, _), true) -> ( nonvar(E) -> print(E) ; print(X) ) ; print(no) ), nl.

main :-
	t(urlenc('é', X1, []), X1),
	t(urlenc('aÿ €b/9', X2, []), X2),
	t(urlenc("naïve", X3, []), X3),
	t(( urlenc('à ô 日本', X4, []), urlenc(Y4, X4, []) ), Y4),
	t(uri_encoded(path, 'é/ü', X5), X5),
	t(uri_components('É://h/p', X6), X6),
	t(uri_is_global('hÉt://x/'), yes),
	t(uri_normalized('HTTP://EXAMPLE.org/%c3%a9', X7), X7).
