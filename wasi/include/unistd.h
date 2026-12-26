/* unistd.h for WASI: declares the identity functions that wasi-libc leaves out
 * because WASI has no users. wasi/compat.c implements them. */
#ifndef LODEBEAR_WASI_UNISTD_H
#define LODEBEAR_WASI_UNISTD_H

#include_next <unistd.h>
#include <sys/types.h>

uid_t getuid(void);
uid_t geteuid(void);
gid_t getgid(void);
gid_t getegid(void);

#endif
