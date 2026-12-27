/*
 * POSIX functions that tar, unzip and cpio need and wasi-libc does not
 * provide, and corrections for libc functions.
 *
 * Files in a Lodebear WASI guest belong to the host. The guest sees no owner,
 * no group and no permission bits, and it cannot set them. It is one process
 * without users.
 */

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>

#include "wasi_compat.h"

/* Identity. WASI has no users: report one fixed unprivileged identity. */

#define COMPAT_UID 1000
#define COMPAT_GID 1000

uid_t getuid(void) { return COMPAT_UID; }
uid_t geteuid(void) { return COMPAT_UID; }
gid_t getgid(void) { return COMPAT_GID; }
gid_t getegid(void) { return COMPAT_GID; }

/* User and group names. There are none: cpio uses the numbers. */

struct passwd *getpwuid(uid_t uid) {
	(void)uid;
	errno = ENOENT;
	return NULL;
}

struct passwd *getpwnam(const char *name) {
	(void)name;
	errno = ENOENT;
	return NULL;
}

struct group *getgrgid(gid_t gid) {
	(void)gid;
	errno = ENOENT;
	return NULL;
}

struct group *getgrnam(const char *name) {
	(void)name;
	errno = ENOENT;
	return NULL;
}

/* The usual default. No file has permission bits that a mask could clear. */
mode_t umask(mode_t mask) {
	(void)mask;
	return 022;
}

/* Corrections for libc functions. The build script passes --wrap=stat and so
 * on to the linker: calls to stat() go to __wrap_stat(), and __real_stat() is
 * the function in libc. */

/* Permission bits. libc reports the file type only. An archive with mode 0 for
 * every file would be useless elsewhere, so report the usual modes. */
static int add_mode(int result, struct stat *st) {
	if (result == 0 && (st->st_mode & 07777) == 0)
		st->st_mode |= S_ISDIR(st->st_mode) ? 0755 :
		    S_ISLNK(st->st_mode) ? 0777 : 0644;
	return result;
}

int __real_stat(const char *path, struct stat *st);
int __real_lstat(const char *path, struct stat *st);
int __real_fstat(int fd, struct stat *st);
int __real_fstatat(int dirfd, const char *path, struct stat *st, int flags);

int __wrap_stat(const char *path, struct stat *st) {
	return add_mode(__real_stat(path, st), st);
}

int __wrap_lstat(const char *path, struct stat *st) {
	return add_mode(__real_lstat(path, st), st);
}

int __wrap_fstat(int fd, struct stat *st) {
	return add_mode(__real_fstat(fd, st), st);
}

int __wrap_fstatat(int dirfd, const char *path, struct stat *st, int flags) {
	return add_mode(__real_fstatat(dirfd, path, st, flags), st);
}

/* libc fails with ENOSYS because WASI cannot set permission bits. The tools
 * would report an error for every file, so treat that one case as success. */
int __real_chmod(const char *path, mode_t mode);
int __real_fchmod(int fd, mode_t mode);

int __wrap_chmod(const char *path, mode_t mode) {
	int result = __real_chmod(path, mode);

	return result == -1 && errno == ENOSYS ? 0 : result;
}

int __wrap_fchmod(int fd, mode_t mode) {
	int result = __real_fchmod(fd, mode);

	return result == -1 && errno == ENOSYS ? 0 : result;
}

/* The time of a symbolic link. The sandbox cannot set it. It has no use, so
 * do not report an error for each link. */
int __real_utimensat(int dirfd, const char *path, const struct timespec times[2],
    int flags);

int __wrap_utimensat(int dirfd, const char *path, const struct timespec times[2],
    int flags) {
	struct stat st;
	int result = __real_utimensat(dirfd, path, times, flags);

	if (result == -1 && errno == ENOTSUP && (flags & AT_SYMLINK_NOFOLLOW)) {
		if (__real_fstatat(dirfd, path, &st, flags) == 0 && S_ISLNK(st.st_mode))
			return 0;
		errno = ENOTSUP;
	}
	return result;
}

/* A blocking write. libc returns after the part that the host takes at once.
 * unzip expects that write() takes everything, as it does on other systems. */
ssize_t __real_write(int fd, const void *data, size_t length);

ssize_t __wrap_write(int fd, const void *data, size_t length) {
	size_t done = 0;

	do {
		ssize_t n = __real_write(fd, (const char *)data + done,
		    length - done);

		if (n <= 0)
			return done > 0 ? (ssize_t)done : n;
		done += n;
	} while (done < length);
	return done;
}

/* Hard links. The sandbox refuses them with EPERM. Make a copy instead, and
 * remember it: a cpio archive has the data of a file only once, at its last
 * link, so the earlier copies get it with wasi_update_links(). */

struct copy {
	struct copy *next;
	char *path;
	char target[];
};
static struct copy *copies;

static void remember_copy(const char *target, const char *path) {
	size_t length = strlen(target) + 1;
	struct copy *copy = malloc(sizeof *copy + length);

	if (copy == NULL)
		return;
	if ((copy->path = strdup(path)) == NULL) {
		free(copy);
		return;
	}
	memcpy(copy->target, target, length);
	copy->next = copies;
	copies = copy;
}

/* Copy a file with its time to a new or, with O_TRUNC, to an existing one. */
static int copy_file(const char *from, const char *to, int flags) {
	static char buffer[64 * 1024];
	struct stat st;
	ssize_t n = -1;
	int in, out = -1, error;

	in = open(from, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (in == -1)
		return -1;
	if (fstat(in, &st) == 0)
		out = open(to, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | flags, 0666);
	if (out != -1) {
		while ((n = read(in, buffer, sizeof buffer)) > 0)
			if (__wrap_write(out, buffer, n) != n) {
				n = -1;
				break;
			}
		if (n == 0)
			futimens(out, (struct timespec[]){st.st_atim, st.st_mtim});
	}
	error = errno;
	if (out != -1)
		close(out);
	close(in);
	errno = error;
	return n == 0 ? 0 : -1;
}

int __real_linkat(int fromfd, const char *from, int tofd, const char *to, int flags);

int __wrap_linkat(int fromfd, const char *from, int tofd, const char *to, int flags) {
	struct stat st;
	char target[PATH_MAX];
	ssize_t length;
	int result = __real_linkat(fromfd, from, tofd, to, flags);

	if (result == 0 || errno != EPERM || fromfd != AT_FDCWD || tofd != AT_FDCWD)
		return result;
	if (lstat(from, &st) == -1)
		return -1;
	if (S_ISLNK(st.st_mode)) {
		length = readlink(from, target, sizeof target - 1);
		if (length == -1)
			return -1;
		target[length] = '\0';
		return symlink(target, to);
	}
	if (!S_ISREG(st.st_mode)) {
		errno = EPERM;
		return -1;
	}
	if (copy_file(from, to, O_CREAT | O_EXCL) == -1)
		return -1;
	remember_copy(from, to);
	return 0;
}

int wasi_update_links(const char *target, const char *path) {
	const struct copy *copy;
	bool copied = false;

	for (copy = copies; copy != NULL; copy = copy->next)
		if (strcmp(copy->target, target) == 0 && strcmp(copy->path, path) == 0)
			copied = true;
	/* With real links the data is already in all files. */
	if (!copied)
		return 0;
	for (copy = copies; copy != NULL; copy = copy->next)
		if (strcmp(copy->target, target) == 0 && strcmp(copy->path, path) != 0 &&
		    copy_file(path, copy->path, O_TRUNC) == -1)
			return -1;
	return copy_file(path, target, O_TRUNC);
}

/* Messages. The sandbox stops a program as soon as the reader of its output is
 * gone, as in "tar xvf a.tar 2>&1 | head -5", and the files after the fifth one
 * would be missing. Keep everything that stdio writes to standard output and
 * standard error in memory, in this order, and write it when the program ends.
 * stdio uses writev(). libarchive writes archives and file data with write(),
 * which does not wait. */

struct message {
	struct message *next;
	int fd;
	size_t length, size;
	char text[];
};
static struct message *first_message, *last_message;
static bool holding;

ssize_t __real_writev(int fd, const struct iovec *iov, int count);

ssize_t __wrap_writev(int fd, const struct iovec *iov, int count) {
	struct message *m = last_message;
	size_t length = 0;
	int i;

	if (!holding || (fd != STDOUT_FILENO && fd != STDERR_FILENO))
		return __real_writev(fd, iov, count);
	for (i = 0; i < count; i++)
		length += iov[i].iov_len;
	if (m == NULL || m->fd != fd || m->size - m->length < length) {
		size_t size = length < 4096 ? 4096 : length;

		m = malloc(sizeof *m + size);
		if (m == NULL)
			return __real_writev(fd, iov, count);
		m->next = NULL;
		m->fd = fd;
		m->length = 0;
		m->size = size;
		if (last_message == NULL)
			first_message = m;
		else
			last_message->next = m;
		last_message = m;
	}
	for (i = 0; i < count; i++) {
		memcpy(m->text + m->length, iov[i].iov_base, iov[i].iov_len);
		m->length += iov[i].iov_len;
	}
	return length;
}

static void write_messages(void) {
	struct message *m;

	fflush(stdout);
	holding = false;
	for (m = first_message; m != NULL; m = m->next)
		if (__wrap_write(m->fd, m->text, m->length) == -1)
			break;
}

void wasi_hold_messages(void) {
	if (!holding && atexit(write_messages) == 0)
		holding = true;
}

/* Temporary files. Other systems keep the data of an open file that has no
 * name. The sandbox does not, so remove the file at the end. */

struct temporary {
	struct temporary *next;
	char path[];
};
static struct temporary *temporaries;

static void unlink_temporaries(void) {
	for (; temporaries != NULL; temporaries = temporaries->next)
		unlink(temporaries->path);
}

void wasi_unlink_at_exit(const char *path) {
	size_t length = strlen(path) + 1;
	struct temporary *t = malloc(sizeof *t + length);

	if (t == NULL || (temporaries == NULL && atexit(unlink_temporaries) != 0)) {
		free(t);
		return;
	}
	memcpy(t->path, path, length);
	t->next = temporaries;
	temporaries = t;
}

/* The archive that the program writes. A packed directory can contain it, and
 * it must not go into itself. The usual check with st_dev and st_ino does not
 * work: st_ino is a hash that can change while the file grows. */

static char *archive_path;

void wasi_set_archive(const char *path) {
	free(archive_path);
	archive_path = realpath(path, NULL);
}

bool wasi_is_archive(const char *path) {
	char *resolved;
	bool same;

	if (archive_path == NULL)
		return false;
	resolved = realpath(path, NULL);
	same = resolved != NULL && strcmp(resolved, archive_path) == 0;
	free(resolved);
	return same;
}
