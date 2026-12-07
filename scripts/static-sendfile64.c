/* DIST-static: snap-server (ficus reactor) imports sendfile64. musl 1.2.4 and later do not offer that name to a static link.
   musl's off_t is 64 bits, so its sendfile is the same function. Linked into the static build only (dist-static.sh). */
#include <sys/sendfile.h>

ssize_t sendfile64(int out_fd, int in_fd, off_t *offset, size_t count)
{
    return sendfile(out_fd, in_fd, offset, count);
}
