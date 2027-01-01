/* Show the C64 in a web browser and take touches back, also in browsers as old as Safari on iOS 9.
 *
 * Asks a stream server for the C64's picture (TCP port 64, then UDP), and passes on over a
 * WebSocket what changed since the picture that the browser had last. A browser says when it has drawn
 * a picture, and only then gets another, so a slow one gets fewer pictures instead of late ones.
 * Touches go to a TeensyROM+ as MouseInput (64 F7, TCP port 2112). docs/protocol.md describes both sides.
 *
 * Build it in the repository's folder, because it takes in the page, web/c64_web.html:
 *     gcc -O2 -o c64_web web/c64_web.c -lpthread
 *
 * To the browser, as text: "palettes NAME:RRGGBB,...;...", "state playing|waiting|failed", "problem WORDS".
 * As binary: a picture, see encode(). From the browser, as binary: 0 = a picture is drawn;
 * 1, down, x, y (two bytes each, high byte first) = a touch, 0 to 65535 over the whole picture; 2 = menu.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include "palettes.h"

__asm__(".section .rodata\n.global page, page_end\npage: .incbin \"web/c64_web.html\"\npage_end: .byte 0\n.previous\n");
extern const char page[], page_end[];

enum { LINE = 192, NTSC = 240, PAL = 272, SIZE = LINE * PAL, PACKET = 780 };
enum { CLIENTS = 16, VIEWERS = 4, IN_FLIGHT = 2, OUT = 2 * SIZE };

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

/* Connected within two seconds, or -1. */
static int connect_to(const char *host, const char *port)
{
    struct addrinfo want = {.ai_family = AF_INET, .ai_socktype = SOCK_STREAM}, *to;
    if (getaddrinfo(host, port, &want, &to))
        return -1;
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0), one = 1;
    struct timeval limit = {2, 0};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit)); /* counts for connect() too */
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    if (connect(fd, to->ai_addr, to->ai_addrlen)) {
        close(fd);
        fd = -1;
    }
    freeaddrinfo(to);
    return fd;
}

/* ---- touches, on a thread of their own because the TeensyROM can take its time ------------- */

struct touch {
    int down, keep; /* keep: don't put a later place into this one */
    uint16_t x, y;  /* 0 to 65535 over what the TeensyROM takes for the picture */
};

enum { TOUCHES = 32 };
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t more = PTHREAD_COND_INITIALIZER;
static struct touch touches[TOUCHES];
static int touches_waiting;
static char problem[160]; /* for the browsers */
static int wake[2];       /* a byte here makes the main loop look at it */
static const char *tr_host = "127.0.0.1", *tr_port = "2112";

static void add_touch(int down, int keep, uint16_t x, uint16_t y)
{
    pthread_mutex_lock(&lock);
    struct touch *last = &touches[touches_waiting ? touches_waiting - 1 : 0];
    if (touches_waiting && down && last->down && !last->keep && !keep)
        last->x = x, last->y = y;
    else if (touches_waiting < TOUCHES)
        touches[touches_waiting++] = (struct touch){down, keep, x, y};
    else if (!down) /* the finger must come up, whatever else gets lost */
        *last = (struct touch){0, 1, x, y};
    pthread_cond_signal(&more);
    pthread_mutex_unlock(&lock);
}

static void complain(const char *format, ...)
{
    va_list args;
    va_start(args, format);
    pthread_mutex_lock(&lock);
    vsnprintf(problem, sizeof(problem), format, args);
    pthread_mutex_unlock(&lock);
    va_end(args);
    fprintf(stderr, "%s\n", problem);
    if (write(wake[1], "", 1) < 0) {} /* full is as good */
}

/* 1 if the TeensyROM said yes, 0 if it said no and the connection can go on, -1 if it can't. */
static int answer(int fd)
{
    uint8_t token[2];
    char text[100];
    size_t size = 0;
    if (recv(fd, token, 2, MSG_WAITALL) != 2) {
        complain("The TeensyROM doesn't answer");
        return -1;
    }
    if (token[0] == 0xCC && token[1] == 0x64)
        return 1;
    if (token[0] != 0x7F || token[1] != 0x9B) {
        complain(token[0] == 'U' ? "This TeensyROM firmware has no touch screen" : "The TeensyROM's answer was out of step");
        return -1;
    }
    struct pollfd p = {fd, POLLIN, 0};
    while (size < sizeof(text) - 1 && poll(&p, 1, 300) > 0 && recv(fd, text + size, 1, 0) == 1 && text[size] != '\n')
        size++;
    while (size && (text[size - 1] == '\r' || text[size - 1] == '\n'))
        size--;
    text[size] = 0;
    complain("TeensyROM: %s", size ? text : "no");
    return strstr(text, "Timeout!") ? -1 : 0; /* part of the command got lost, so start over */
}

static int send_touch(int fd, const struct touch *t)
{
    const uint8_t token[2] = {0x64, 0xF7};
    const uint8_t input[7] = {t->down ? 3 : 1, 0, t->x >> 8, t->x, t->y >> 8, t->y, 0};
    /* Nothing goes after the token until the answer: firmware without the command would take it for others. */
    if (send(fd, token, 2, MSG_NOSIGNAL) != 2)
        return -1;
    int ok = answer(fd);
    if (ok < 1)
        return ok;
    return send(fd, input, 7, MSG_NOSIGNAL) == 7 ? answer(fd) : -1;
}

static void *touch_thread(void *unused)
{
    int fd = -1, was_down = 0;
    double pressed = 0;
    for (;;) {
        pthread_mutex_lock(&lock);
        while (!touches_waiting)
            pthread_cond_wait(&more, &lock);
        struct touch t = touches[0];
        memmove(touches, touches + 1, --touches_waiting * sizeof(t));
        pthread_mutex_unlock(&lock);

        if (t.down && !was_down)
            pressed = now();
        if (!t.down && was_down) { /* long enough for a program that looks once in a while */
            double left = pressed + 0.06 - now();
            if (left > 0)
                usleep(left * 1e6);
        }
        was_down = t.down;
        /* The other side may have hung up since the last touch, so try a kept connection and then a new one */
        char byte;
        if (fd >= 0 && recv(fd, &byte, 1, MSG_DONTWAIT | MSG_PEEK) >= 0) {
            close(fd);
            fd = -1;
        }
        if (fd < 0) {
            fd = connect_to(tr_host, tr_port);
            struct timeval limit = {7, 0};
            if (fd < 0) {
                complain("Can't reach the TeensyROM");
                continue;
            }
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
        }
        if (send_touch(fd, &t) < 0) {
            close(fd);
            fd = -1;
        }
    }
    return unused;
}

/* MouseInput's absolute report covers what the firmware takes for the visible frame, which isn't quite our
 * picture. From its LightPenMath.h: a light pen position of -6 to 206 (NTSC) or 198 (PAL) across, where the
 * screen starts at 12 and a step is two pixels, and raster lines 22 to 262 (NTSC) or 16 to 299 (PAL), where the
 * screen starts at 51. In our picture it starts at pixel 32, line 20 (NTSC) or 35 (PAL). */
static uint16_t share(double v, double from, double to)
{
    v = (v - from) / (to - from);
    return (v < 0 ? 0 : v > 1 ? 1 : v) * 65535 + 0.5;
}

static void touch_at(int down, int first, unsigned x, unsigned y, int height)
{
    const int pal = height == PAL;
    const double pen = 12 + (x / 65535.0 * 2 * LINE - 32) / 2, line = 51 + y / 65535.0 * height - (pal ? 35 : 20);
    add_touch(down, first, share(pen, -6, pal ? 198 : 206), pal ? share(line, 16, 299) : share(line, 22, 262));
}

/* ---- the picture ------------------------------------------------------------------------- */

static uint8_t incoming[SIZE], picture[SIZE]; /* two pixels a byte, the left one in the low half */
static int height = NTSC;
static unsigned pictures;     /* how many have come */
static double last_picture = -1e9;

static void picture_done(void)
{
    memcpy(picture, incoming, SIZE);
    pictures++;
    last_picture = now();
}

/* 12 bytes, low bytes first: packet number, picture number, line (bit 15: the last packet of the picture),
 * pixels per line, lines per packet, bits per pixel, encoding. Then four lines. */
static void packet(const uint8_t *p, ssize_t size)
{
    static int number = -1, fresh;
    const int line = (p[4] | p[5] << 8) & 0x7FFF, n = p[2] | p[3] << 8;
    if (size != PACKET || p[6] != 0x80 || p[7] != 1 || p[8] != 4 || p[9] != 4 || line > PAL - 4)
        return;
    if (n != number && number >= 0) {
        if ((int16_t)(n - number) < 0 && (int16_t)(n - number) >= -8)
            return; /* overtaken by the next picture */
        if (fresh)
            picture_done(); /* its last packet was lost */
    }
    number = n;
    memcpy(incoming + line * LINE, p + 12, 4 * LINE);
    fresh = 1;
    if (p[5] & 0x80) {
        height = line + 4 <= NTSC ? NTSC : PAL;
        fresh = 0;
        picture_done();
    }
}

static uint8_t *operation(uint8_t *out, int kind, int length)
{
    if (length < 64) {
        *out++ = kind << 6 | (length - 1);
    } else {
        *out++ = kind << 6 | 63;
        *out++ = length >> 8;
        *out++ = length;
    }
    return out;
}

/* Two bytes of height, high byte first, and then what to do from the first byte of the picture on. An operation
 * is a byte: the kind in the high two bits, and the length - 1, where 63 means that the length follows in two
 * bytes, high byte first. Kind 0: as in the last picture. 1: these bytes. 2: this one byte, over and over. */
static size_t encode(uint8_t *to, const uint8_t *was)
{
    const int size = height * LINE;
    uint8_t *out = to;
    *out++ = height >> 8, *out++ = height;
    int start = 0; /* of the bytes that are still to be sent as they are */
    for (int i = 0; i < size;) {
        int same = 0, run = 1;
        while (i + same + 8 <= size && !memcmp(picture + i + same, was + i + same, 8))
            same += 8;
        while (i + same < size && picture[i + same] == was[i + same])
            same++;
        if (same < 3)
            while (i + run < size && picture[i + run] == picture[i])
                run++;
        if (same < 3 && run < 4 && i + same < size) {
            i++;
            continue;
        }
        if (i > start) {
            out = operation(out, 1, i - start);
            memcpy(out, picture + start, i - start);
            out += i - start;
        }
        if (same >= 3 || i + same == size) {
            if (i + same < size) /* the rest stays as it is without saying so */
                out = operation(out, 0, same);
            i += same;
        } else {
            out = operation(out, 2, run);
            *out++ = picture[i];
            i += run;
        }
        start = i;
    }
    if (start < size) {
        out = operation(out, 1, size - start);
        memcpy(out, picture + start, size - start);
        out += size - start;
    }
    return out - to;
}

/* ---- the source of the picture ------------------------------------------------------------ */

static const char *stream_host = "127.0.0.1", *stream_port = "64";
static struct in_addr stream_address; /* packets from others don't count */
static int udp;

static int ask(int start)
{
    struct sockaddr_in here, there;
    socklen_t size = sizeof(here), size2 = sizeof(there);
    uint8_t message[64] = {start ? 0x20 : 0x30, 0xFF};
    int fd = connect_to(stream_host, stream_port), length = 0;
    if (fd < 0)
        return 0;
    getsockname(fd, (struct sockaddr *)&here, &size);
    getpeername(fd, (struct sockaddr *)&there, &size2);
    stream_address = there.sin_addr;
    if (start) {
        struct sockaddr_in at;
        socklen_t size3 = sizeof(at);
        getsockname(udp, (struct sockaddr *)&at, &size3);
        length = 2 + sprintf((char *)message + 6, "%s:%d", inet_ntoa(here.sin_addr), ntohs(at.sin_port));
    }
    message[2] = length;
    int ok = send(fd, message, 4 + length, MSG_NOSIGNAL) == 4 + length;
    close(fd);
    return ok;
}

/* ---- web ----------------------------------------------------------------------------------- */

static struct client {
    int fd, viewer, closing, down;
    double since;             /* the last sign of life that was due */
    size_t have, done, size;  /* bytes in `in`; of `out` sent, and to send */
    unsigned seen;            /* the number of the picture it has */
    int in_flight;            /* pictures that it hasn't drawn yet */
    unsigned x, y;
    uint8_t in[4096], out[OUT], was[SIZE];
} clients[CLIENTS];

static void drop(struct client *c)
{
    if (c->down)
        touch_at(0, 0, c->x, c->y, height);
    close(c->fd);
    c->fd = -1;
    c->viewer = c->down = 0;
}

static void flush(struct client *c)
{
    while (c->done < c->size) {
        ssize_t n = send(c->fd, c->out + c->done, c->size - c->done, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (n < 0 && errno == EAGAIN)
            return;
        if (n <= 0) {
            drop(c);
            return;
        }
        c->done += n;
    }
    c->done = c->size = 0;
    if (c->closing)
        drop(c);
}

/* Where the content of a message goes, with space for the longest header before it. */
static uint8_t *message_space(struct client *c, size_t length)
{
    memmove(c->out, c->out + c->done, c->size - c->done);
    c->size -= c->done, c->done = 0;
    return c->size + length + 4 <= OUT ? c->out + c->size + 4 : NULL;
}

static void message(struct client *c, int kind, uint8_t *content, size_t length)
{
    uint8_t *head = c->out + c->size;
    *head++ = 0x80 | kind;
    if (length < 126) {
        *head++ = length;
    } else {
        *head++ = 126, *head++ = length >> 8, *head++ = length;
    }
    memmove(head, content, length);
    c->size = head + length - c->out;
}

static void say(struct client *c, int kind, const void *what, size_t length)
{
    uint8_t *to = message_space(c, length);
    if (!to)
        return;
    memcpy(to, what, length);
    message(c, kind, to, length);
    flush(c);
}

static void tell_all(const char *text)
{
    for (struct client *c = clients; c < clients + CLIENTS; c++)
        if (c->fd >= 0 && c->viewer)
            say(c, 1, text, strlen(text));
}

static void send_picture(struct client *c)
{
    if (c->fd < 0 || !c->viewer || c->closing || c->size || c->in_flight >= IN_FLIGHT || c->seen == pictures)
        return;
    /* An encoded picture is at most a little larger than the picture, so it fits. With NTSC too, it is under 64 KB. */
    uint8_t *to = message_space(c, 0);
    size_t length = encode(to, c->was);
    memcpy(c->was, picture, SIZE);
    c->seen = pictures;
    if (!c->in_flight++)
        c->since = now();
    message(c, 2, to, length);
    flush(c);
}

/* FIPS 180-4, for the WebSocket's handshake only. */
static void sha1(const char *text, uint8_t digest[20])
{
    uint8_t block[128] = {0};
    uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    const size_t length = strlen(text), size = length < 56 ? 64 : 128; /* always 60 here */
    memcpy(block, text, length);
    block[length] = 0x80;
    block[size - 2] = length >> 5, block[size - 1] = length << 3;
    for (size_t at = 0; at < size; at += 64) {
        uint32_t w[80], a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
        for (int i = 0; i < 80; i++) {
            const uint8_t *p = &block[at + (i & 15) * 4];
            uint32_t v = i < 16 ? (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3] : w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
            w[i] = i < 16 ? v : v << 1 | v >> 31;
            uint32_t f = i < 20 ? ((b & c) | (~b & d)) + 0x5A827999 : i < 40 ? (b ^ c ^ d) + 0x6ED9EBA1
                       : i < 60 ? ((b & c) | (b & d) | (c & d)) + 0x8F1BBCDC : (b ^ c ^ d) + 0xCA62C1D6;
            f += (a << 5 | a >> 27) + e + w[i];
            e = d, d = c, c = b << 30 | b >> 2, b = a, a = f;
        }
        h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e;
    }
    for (int i = 0; i < 20; i++)
        digest[i] = h[i / 4] >> (24 - i % 4 * 8);
}

static void base64(const uint8_t *from, int length, char *to)
{
    static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    for (int i = 0; i < length; i += 3) {
        uint32_t v = from[i] << 16 | (i + 1 < length ? from[i + 1] << 8 : 0) | (i + 2 < length ? from[i + 2] : 0);
        for (int k = 0; k < 4; k++)
            *to++ = i + k <= length ? digits[v >> (18 - 6 * k) & 63] : '=';
    }
    *to = 0;
}

/* The value of a header field, or "". */
static void field(const char *request, const char *name, char *to, size_t space)
{
    const size_t length = strlen(name);
    *to = 0;
    for (const char *line = strstr(request, "\r\n"); line; line = strstr(line, "\r\n")) {
        line += 2;
        if (strncasecmp(line, name, length) || line[length] != ':')
            continue;
        line += length + 1;
        line += strspn(line, " \t");
        size_t n = strcspn(line, "\r\n");
        snprintf(to, space, "%.*s", (int)n, line);
        return;
    }
}

static const char *state = "waiting";

static void respond(struct client *c, const char *status, const char *kind, const char *body, size_t length)
{
    c->size = sprintf((char *)c->out, "HTTP/1.1 %s\r\nContent-Type: %s; charset=utf-8\r\nContent-Length: %zu\r\n"
                      "Cache-Control: no-cache\r\nConnection: close\r\n\r\n", status, kind, length);
    memcpy(c->out + c->size, body, length);
    c->size += length;
    c->closing = 1;
    flush(c);
}

static void request(struct client *c, const char *text)
{
    char upgrade[32], key[64], origin[128], host[120], accept[32];
    int viewers = 0;
    for (int i = 0; i < CLIENTS; i++)
        viewers += clients[i].fd >= 0 && clients[i].viewer;
    field(text, "Upgrade", upgrade, sizeof(upgrade));
    field(text, "Sec-WebSocket-Key", key, sizeof(key));
    field(text, "Origin", origin, sizeof(origin));
    field(text, "Host", host, sizeof(host));
    if (!strcasecmp(upgrade, "websocket") && *key) {
        /* Another site that is open in the browser must not press things here */
        const char *from = strstr(origin, "://");
        if (*origin && (!from || strcasecmp(from + 3, host)))
            return respond(c, "403 Forbidden", "text/plain", "Not from this page", 18);
        if (viewers >= VIEWERS)
            return respond(c, "503 Service Unavailable", "text/plain", "Too many browsers", 17);
        char joined[128];
        uint8_t digest[20];
        snprintf(joined, sizeof(joined), "%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11", key);
        sha1(joined, digest);
        base64(digest, 20, accept);
        c->size = sprintf((char *)c->out, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          "Sec-WebSocket-Accept: %s\r\n\r\n", accept);
        c->viewer = 1;
        c->in_flight = 0;
        c->seen = pictures;
        memset(c->was, 0, SIZE); /* as the page's own is at first */
        char words[600] = "palettes ";
        for (int i = 0; i < PALETTES; i++) {
            sprintf(words + strlen(words), "%s%s:", i ? ";" : "", palettes[i].name);
            for (int k = 0; k < 16; k++)
                sprintf(words + strlen(words), "%s%06X", k ? "," : "", (unsigned)palettes[i].color[k]);
        }
        say(c, 1, words, strlen(words));
        if (c->fd >= 0) {
            snprintf(words, sizeof(words), "state %s", state);
            say(c, 1, words, strlen(words));
        }
    } else if (!strncmp(text, "GET / ", 6) || !strncmp(text, "GET /?", 6)) {
        respond(c, "200 OK", "text/html", page, page_end - page);
    } else {
        respond(c, "404 Not Found", "text/plain", "Not here", 8);
    }
}

static void from_viewer(struct client *c, int kind, const uint8_t *m, size_t length)
{
    if (kind == 8) {
        say(c, 8, m, length);
        if (c->fd >= 0)
            drop(c);
    } else if (kind == 9) {
        say(c, 10, m, length);
    } else if (kind == 2 && length == 1 && m[0] == 0) {
        c->in_flight -= c->in_flight > 0;
        c->since = now();
        send_picture(c);
    } else if (kind == 2 && length == 6 && m[0] == 1 && (m[1] || c->down)) {
        const int first = m[1] && !c->down;
        c->down = m[1] != 0;
        c->x = m[2] << 8 | m[3], c->y = m[4] << 8 | m[5];
        touch_at(c->down, first, c->x, c->y, height);
    } else if (kind == 2 && length == 1 && m[0] == 2) {
        /* The firmware's own gesture: a swipe up from the bottom border */
        add_touch(1, 1, 32768, 63000);
        add_touch(1, 1, 32768, 48000);
        add_touch(1, 1, 32768, 32768);
        add_touch(0, 1, 32768, 32768);
    }
}

static void receive(struct client *c)
{
    ssize_t n = recv(c->fd, c->in + c->have, sizeof(c->in) - 1 - c->have, MSG_DONTWAIT);
    if (n < 0 && errno == EAGAIN)
        return;
    if (n <= 0) {
        drop(c);
        return;
    }
    c->have += n;
    if (!c->viewer) {
        c->in[c->have] = 0;
        char *end = strstr((char *)c->in, "\r\n\r\n");
        if (end && !c->size) {
            end[2] = 0;
            c->have = 0; /* a browser waits for the answer before it says more */
            request(c, (char *)c->in);
        } else if (c->have == sizeof(c->in) - 1) {
            drop(c);
        }
        return;
    }
    size_t at = 0;
    while (c->fd >= 0 && c->have - at >= 6) {
        uint8_t *m = c->in + at;
        const size_t length = m[1] & 127;
        if (!(m[1] & 128) || length > 125) { /* must be masked, and ours are short */
            drop(c);
            return;
        }
        if (c->have - at < 6 + length)
            break;
        for (size_t i = 0; i < length; i++)
            m[6 + i] ^= m[2 + i % 4];
        from_viewer(c, m[0] & 15, m + 6, length);
        at += 6 + length;
    }
    memmove(c->in, c->in + at, c->have - at);
    c->have -= at;
}

static void welcome(int server)
{
    int fd = accept4(server, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK), one = 1, idle = 20;
    if (fd < 0)
        return;
    for (struct client *c = clients; c < clients + CLIENTS; c++)
        if (c->fd < 0) {
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
            setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof(one));
            setsockopt(fd, IPPROTO_TCP, TCP_KEEPIDLE, &idle, sizeof(idle));
            setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &idle, sizeof(idle));
            c->fd = fd;
            c->viewer = c->closing = c->down = c->in_flight = 0;
            c->have = c->done = c->size = 0;
            c->since = now();
            return;
        }
    close(fd);
}

static volatile sig_atomic_t stopping;

static void stop(int signal)
{
    stopping = signal;
}

int main(int argc, char **argv)
{
    const char *listen_at = "0.0.0.0";
    int port = 8064, option;
    static const struct option options[] = {
        {"port", 1, NULL, 'p'}, {"listen", 1, NULL, 'l'}, {"stream", 1, NULL, 's'}, {"stream-port", 1, NULL, 'S'},
        {"tr", 1, NULL, 't'}, {"tr-port", 1, NULL, 'T'}, {0}};
    while ((option = getopt_long(argc, argv, "", options, NULL)) != -1)
        switch (option) {
        case 'p': port = atoi(optarg); break;
        case 'l': listen_at = optarg; break;
        case 's': stream_host = optarg; break;
        case 'S': stream_port = optarg; break;
        case 't': tr_host = optarg; break;
        case 'T': tr_port = optarg; break;
        default:
            fprintf(stderr, "usage: %s [--port 8064] [--listen ADDRESS]\n"
                    "  [--stream HOST] [--stream-port 64]  the stream server, normally on this computer\n"
                    "  [--tr HOST] [--tr-port 2112]        the TeensyROM+, or what passes commands on to it, normally this computer\n", argv[0]);
            return 2;
        }

    struct sockaddr_in at = {.sin_family = AF_INET, .sin_port = htons(port)}, any = {.sin_family = AF_INET};
    if (inet_pton(AF_INET, listen_at, &at.sin_addr) != 1) {
        fprintf(stderr, "%s is not an address\n", listen_at);
        return 2;
    }
    int server = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0), one = 1, space = 1 << 20;
    setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    udp = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    setsockopt(udp, SOL_SOCKET, SO_RCVBUF, &space, sizeof(space));
    if (bind(server, (struct sockaddr *)&at, sizeof(at)) || listen(server, 8) || bind(udp, (struct sockaddr *)&any, sizeof(any)) ||
        pipe2(wake, O_CLOEXEC | O_NONBLOCK)) {
        perror("c64_web");
        return 1;
    }
    struct sigaction action = {.sa_handler = stop};
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGTERM, &action, NULL);
    for (int i = 0; i < CLIENTS; i++)
        clients[i].fd = -1;
    pthread_t thread;
    pthread_create(&thread, NULL, touch_thread, NULL);
    fprintf(stderr, "open http://%s:%d/ in a browser\n", *listen_at == '0' ? "(this computer)" : listen_at, port);

    int streaming = 0;
    double asked = -1e9;
    while (!stopping) {
        struct pollfd p[3 + CLIENTS] = {{server, POLLIN, 0}, {udp, POLLIN, 0}, {wake[0], POLLIN, 0}};
        for (int i = 0; i < CLIENTS; i++) /* a negative number is left out */
            p[3 + i] = (struct pollfd){clients[i].fd, POLLIN | (clients[i].size ? POLLOUT : 0), 0};
        if (poll(p, 3 + CLIENTS, 250) < 0)
            continue;

        if (p[1].revents) {
            const unsigned before = pictures;
            uint8_t data[PACKET + 1];
            struct sockaddr_in from;
            for (int i = 0; i < 100; i++) {
                socklen_t size = sizeof(from);
                ssize_t n = recvfrom(udp, data, sizeof(data), 0, (struct sockaddr *)&from, &size);
                if (n < 0)
                    break;
                if (from.sin_addr.s_addr == stream_address.s_addr)
                    packet(data, n);
            }
            if (pictures != before)
                for (struct client *c = clients; c < clients + CLIENTS; c++)
                    send_picture(c);
        }
        for (int i = 0; i < CLIENTS; i++) {
            struct client *c = &clients[i];
            if (c->fd >= 0 && p[3 + i].revents & POLLOUT)
                flush(c);
            if (c->fd >= 0 && p[3 + i].revents & (POLLIN | POLLHUP | POLLERR))
                receive(c);
            else if (c->fd >= 0)
                send_picture(c); /* if one had to wait for the last to leave */
        }
        if (p[0].revents)
            welcome(server); /* after the loop above, which goes by the old sockets */
        if (p[2].revents) {
            char bytes[64], words[200];
            while (read(wake[0], bytes, sizeof(bytes)) > 0) {}
            pthread_mutex_lock(&lock);
            snprintf(words, sizeof(words), "problem %s", problem);
            pthread_mutex_unlock(&lock);
            tell_all(words);
        }

        const double t = now();
        int viewers = 0;
        for (struct client *c = clients; c < clients + CLIENTS; c++) {
            /* A page in the background draws nothing; it comes back by itself. Others are given up too. */
            if (c->fd >= 0 && (c->viewer ? c->in_flight > 0 : 1) && t - c->since > 15)
                drop(c);
            viewers += c->fd >= 0 && c->viewer;
        }
        if (viewers) {
            const char *is = t - last_picture < 1.5 ? "playing" : state;
            if (t - last_picture >= 1.5 && (!streaming || t - asked > 4)) {
                asked = t;
                streaming = ask(1);
                is = streaming ? "waiting" : "failed";
            } else if (t - last_picture >= 1.5 && !strcmp(state, "playing")) {
                is = "waiting";
            }
            if (is != state) {
                char words[32];
                state = is;
                snprintf(words, sizeof(words), "state %s", state);
                tell_all(words);
            }
        } else if (streaming) {
            ask(0);
            streaming = 0;
            asked = last_picture = -1e9;
            state = "waiting";
        }
    }
    if (streaming)
        ask(0);
    for (struct client *c = clients; c < clients + CLIENTS; c++)
        if (c->fd >= 0)
            drop(c);
    for (int i = 0; i < 100; i++) { /* let a finger come up first */
        pthread_mutex_lock(&lock);
        int left = touches_waiting;
        pthread_mutex_unlock(&lock);
        if (!left)
            break;
        usleep(10000);
    }
    usleep(200000);
    return 0;
}
