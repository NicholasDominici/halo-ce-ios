/* Adapt Linux socket helpers to Darwin's sockaddr length byte and socket flags. */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <limits.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef SOCK_CLOEXEC
#define SOCK_CLOEXEC 0x80000
#endif
#ifndef SOCK_NONBLOCK
#define SOCK_NONBLOCK 0x40000
#endif
#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0
#endif

static struct sockaddr_storage sockaddr_inward(const void *input, socklen_t size) {
    struct sockaddr_storage address = {0};
    if (size > sizeof(address)) size = sizeof(address);
    if (input && size >= 2) {
        memcpy(&address, input, size);
        const uint8_t *b = (const uint8_t *)input;
        if (b[0] == 0 && (b[1] == AF_INET || b[1] == AF_INET6)) {
            /* Already a Darwin sockaddr built inside posix_net.c (sin_len=0, sin_family=AF_*). */
            address.ss_len = (unsigned char)size;
            address.ss_family = (sa_family_t)b[1];
        } else {
            /* Linux guest sockaddr (16-bit sa_family at offset 0). */
            uint16_t family;
            memcpy(&family, input, 2);
            address.ss_len = (unsigned char)size;
            address.ss_family = (sa_family_t)(family == 10 ? AF_INET6 : family);
        }
    }
    return address;
}

static void sockaddr_outward(void *address, socklen_t size) {
    if (address && size >= 2) {
        sa_family_t fam = ((struct sockaddr *)address)->sa_family;
        /* Internal IPv6 callers inside posix_net.c inspect Darwin's sin6_family directly. */
        if (fam == AF_INET6) return;
        uint16_t family = fam;
        memcpy(address, &family, 2);
    }
}

static int ios_socket(int family, int type, int protocol) {
    int nonblock = (type & SOCK_NONBLOCK) != 0;
    int fd = socket(family, type & ~(SOCK_CLOEXEC | SOCK_NONBLOCK), protocol);
    if (fd >= 0) {
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        if (nonblock) {
            int flags = fcntl(fd, F_GETFL, 0);
            if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
        }
    }
    return fd;
}

static int ios_bind(int fd, const void *p, socklen_t n) {
    struct sockaddr_storage a = sockaddr_inward(p, n);
    return bind(fd, (struct sockaddr *)&a, n);
}
static int ios_connect(int fd, const void *p, socklen_t n) {
    struct sockaddr_storage a = sockaddr_inward(p, n);
    return connect(fd, (struct sockaddr *)&a, n);
}
static int ios_accept4(int fd, void *p, socklen_t *n, int flags) {
    (void)flags;
    int out = accept(fd, p, n);
    if (out >= 0) {
        fcntl(out, F_SETFD, FD_CLOEXEC);
        if (n) sockaddr_outward(p, *n);
    }
    return out;
}
static ssize_t ios_sendto(int fd, const void *p, size_t n, int flags, const void *address, socklen_t size) {
    struct sockaddr_storage a = sockaddr_inward(address, size);
    return sendto(fd, p, n, flags, (struct sockaddr *)&a, size);
}
static ssize_t ios_recvfrom(int fd, void *p, size_t n, int flags, void *address, socklen_t *size) {
    ssize_t out = recvfrom(fd, p, n, flags, address, size);
    if (out >= 0 && size) sockaddr_outward(address, *size);
    return out;
}
static int ios_getsockname(int fd, void *p, socklen_t *n) {
    int r = getsockname(fd, p, n);
    if (!r && n) sockaddr_outward(p, *n);
    return r;
}
static int ios_getpeername(int fd, void *p, socklen_t *n) {
    int r = getpeername(fd, p, n);
    if (!r && n) sockaddr_outward(p, *n);
    return r;
}
static ssize_t ios_getrandom(void *p, size_t size, unsigned flags) {
    (void)flags;
    arc4random_buf(p, size);
    return (ssize_t)size;
}

#define socket ios_socket
#define bind ios_bind
#define connect ios_connect
#define accept4 ios_accept4
#define sendto ios_sendto
#define recvfrom ios_recvfrom
#define getsockname ios_getsockname
#define getpeername ios_getpeername
#define getrandom ios_getrandom
/* Enable mobile code paths (prefer Wi-Fi broadcast route; skip Linux /proc, xdg-mime, and Discord IPC). */
#ifndef __ANDROID__
#define __ANDROID__ 1
#endif
#include "../../linux/src/posix_net.c"
