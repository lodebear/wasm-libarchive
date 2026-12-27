/* pwd.h for WASI: cpio looks up user names. There is no user database, so each
 * lookup in wasi/compat.c finds nothing and cpio uses the number. */
#ifndef LODEBEAR_WASI_PWD_H
#define LODEBEAR_WASI_PWD_H

#include <sys/types.h>

struct passwd {
	char *pw_name;
	uid_t pw_uid;
	gid_t pw_gid;
};

struct passwd *getpwuid(uid_t);
struct passwd *getpwnam(const char *);

#endif
