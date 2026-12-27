/* grp.h for WASI: the group half of pwd.h. */
#ifndef LODEBEAR_WASI_GRP_H
#define LODEBEAR_WASI_GRP_H

#include <sys/types.h>

struct group {
	char *gr_name;
	gid_t gr_gid;
};

struct group *getgrgid(gid_t);
struct group *getgrnam(const char *);

#endif
