#pragma once

#include <stdio.h>

char *tpl_realpath(const char *path);
void tpl_prolog_path(char *path);

// Files, sockets and pipes we open aren't passed on to a program we start, which has just 0 to 2. Where the system can
// open one like that these do, as one started meanwhile in another thread has it otherwise: macOS can't.

#if defined(__linux__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
#define TPL_OPEN_CLOEXEC 1
#else
#define TPL_OPEN_CLOEXEC 0
#endif

int tpl_no_inherit(int fd);				// fd, which can be -1
FILE *tpl_fopen(const char *filename, const char *mode);
int tpl_dup(int fd);
int tpl_pipe(int fds[2]);
