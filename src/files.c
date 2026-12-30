#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "tpl_features.h"
#include "files.h"
#include "threads.h"

#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#elif !defined(__wasi__) && (!TPL_FREESTANDING || TPL_FEATURE_NETWORK)
#include <fcntl.h>
#include <unistd.h>
#define HAVE_FD_FLAGS 1
#endif

#if defined(_WIN32) || defined(__wasi__)
extern char *realpath(const char *path, char *resolved_path);
#endif

char *tpl_realpath(const char *path)
{
#if !TPL_FEATURE_FILESYSTEM
	(void)path;
	return NULL;
#elif defined(_WIN32) || defined(__wasi__)
	// Trealla supplies realpath() on these targets and its NULL-buffer form
	// already uses the TPL allocation family.
	char *path_copy = realpath(path, NULL);

	if (path_copy)
		tpl_prolog_path(path_copy);

	return path_copy;
#else
	// POSIX owns the allocation returned by realpath(path, NULL). Transfer
	// the text into Trealla-owned storage at the boundary.
	char *system_path = realpath(path, NULL);

	if (!system_path)
		return NULL;

	char *path_copy = TPL_strdup(system_path);
	free(system_path);
	return path_copy;
#endif
}

// Paths handed to Prolog use '/' on Windows too, as SWI's do; the Windows API takes either.

void tpl_prolog_path(char *path)
{
#ifdef _WIN32
	for (; *path; path++) {
		if (*path == '\\')
			*path = '/';
	}
#else
	(void)path;
#endif
}

int tpl_no_inherit(int fd)
{
#if HAVE_FD_FLAGS
	if (fd >= 0)
		fcntl(fd, F_SETFD, fd > 2 ? FD_CLOEXEC : 0);
#elif defined(_WIN32)
	if (fd >= 0)
		SetHandleInformation((HANDLE)_get_osfhandle(fd), HANDLE_FLAG_INHERIT, 0);
#endif
	return fd;
}

FILE *tpl_fopen(const char *filename, const char *mode)
{
#if TPL_OPEN_CLOEXEC || defined(_WIN32)
	char tmp[8];
	snprintf(tmp, sizeof(tmp), "%s%s", mode, TPL_OPEN_CLOEXEC ? "e" : "N");
	mode = tmp;
#endif
	FILE *fp = fopen(filename, mode);
#if HAVE_FD_FLAGS
	if (fp)
		tpl_no_inherit(fileno(fp));
#endif
	return fp;
}

#if HAVE_FD_FLAGS || defined(_WIN32)
int tpl_dup(int fd)
{
#if HAVE_FD_FLAGS && defined(F_DUPFD_CLOEXEC)
	return tpl_no_inherit(fcntl(fd, F_DUPFD_CLOEXEC, 0));
#else
	return tpl_no_inherit(dup(fd));
#endif
}
#endif

#if HAVE_FD_FLAGS
int tpl_pipe(int fds[2])
{
#if TPL_OPEN_CLOEXEC
	int ok = pipe2(fds, O_CLOEXEC);
#else
	int ok = pipe(fds);
#endif

	if (!ok) {
		tpl_no_inherit(fds[0]);
		tpl_no_inherit(fds[1]);
	}

	return ok;
}
#endif
