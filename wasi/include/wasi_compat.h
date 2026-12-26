/* Functions of wasi/compat.c that the libarchive sources call on WASI. */
#ifndef LODEBEAR_WASI_COMPAT_H
#define LODEBEAR_WASI_COMPAT_H

#include <stdbool.h>

/* Keep the messages in memory until the program ends. */
void wasi_hold_messages(void);

/* Remove a temporary file when the program ends. */
void wasi_unlink_at_exit(const char *path);

/* Remember the archive that the program writes, and recognize it. */
void wasi_set_archive(const char *path);
bool wasi_is_archive(const char *path);

/* Give the data of the last hard link to the copies that were made before. */
int wasi_update_links(const char *target, const char *path);

#endif
