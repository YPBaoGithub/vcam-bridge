/*
 * vcam_writer.c — Route A frame writer for v4l2loopback
 *
 * Reads fixed-size raw frames and writes them to a V4L2 loopback output
 * device so the Android camera stack can expose it as a virtual camera.
 *
 * Inputs (pick one):
 *   --input pattern        built-in moving color-bar test pattern (no network)
 *   --input stdin          raw frames from stdin
 *   --input tcp[:PORT]     listen on 127.0.0.1:PORT, take frames from one client
 *
 * Output:
 *   --device /dev/videoN   v4l2loopback output device
 *   --width / --height     even numbers required
 *   --format yuyv|nv12
 *   --fps N                pacing for pattern mode (default 30)
 *
 * Raw frame protocol (tcp / stdin):
 *   frame_size = width*height*2      for yuyv
 *   frame_size = width*height*3/2    for nv12
 *   exactly frame_size bytes per frame, no header, no length prefix.
 *
 * Build with NDK clang — see native/build.ps1 or native/build.sh.
 */

#define _GNU_SOURCE

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <arpa/inet.h>
#include <linux/videodev2.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_run = 1;

static void on_signal(int sig) {
    (void)sig;
    g_run = 0;
}

static void print_warning(void) {
    fprintf(stderr,
        "\n============================================================\n"
        " [WARNING] Registering an external video stream as a system camera.\n"
        " [WARNING] The source device MUST be yours or used with its owner's consent.\n"
        " [WARNING] Capturing another person's camera without consent is illegal.\n"
        " [REQUIRED] 1) confirm the source device is authorized\n"
        "            2) be ready to stop and restore the physical camera\n"
        "            3) stop this program and unload v4l2loopback when done\n"
        "============================================================\n\n");
}

/* detach from the terminal: double-fork + setsid, redirect stdio to log */
static int daemonize(void) {
    pid_t pid;
    int fd;

    pid = fork();
    if (pid < 0)
        return -1;
    if (pid > 0)
        _exit(0);
    if (setsid() < 0)
        return -1;
    pid = fork();
    if (pid < 0)
        return -1;
    if (pid > 0)
        _exit(0);
    fd = open("/data/local/tmp/vcam_writer.log",
              O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        dup2(fd, 0);
        dup2(fd, 1);
        dup2(fd, 2);
        if (fd > 2)
            close(fd);
    }
    return 0;
}

/* ---------------- format helpers ---------------- */

static uint32_t parse_fourcc(const char *s) {
    if (strcmp(s, "yuyv") == 0 || strcmp(s, "YUYV") == 0)
        return V4L2_PIX_FMT_YUYV;
    if (strcmp(s, "nv12") == 0 || strcmp(s, "NV12") == 0)
        return V4L2_PIX_FMT_NV12;
    if (strcmp(s, "mjpeg") == 0 || strcmp(s, "MJPEG") == 0 ||
        strcmp(s, "mjpg") == 0 || strcmp(s, "MJPG") == 0)
        return V4L2_PIX_FMT_MJPEG;
    fprintf(stderr, "unknown format: %s (use yuyv|nv12)\n", s);
    exit(2);
}

static size_t frame_size_for(uint32_t w, uint32_t h, uint32_t fourcc) {
    if (fourcc == V4L2_PIX_FMT_YUYV)
        return (size_t)w * h * 2;
    if (fourcc == V4L2_PIX_FMT_NV12)
        return (size_t)w * h * 3 / 2;
    return 0;
}

/* ---------------- test pattern ---------------- */

/* 8 SMPTE-ish bars: Y, Cb, Cr */
static const uint8_t BARS_Y[8]  = {235, 210, 170, 145, 106,  81,  41,  16};
static const uint8_t BARS_CB[8] = {128,  16, 166,  54, 202,  90, 240, 128};
static const uint8_t BARS_CR[8] = {128, 146,  16,  34, 222, 240, 110, 128};

static void fill_yuyv(uint8_t *buf, int w, int h, int frame) {
    int y, x;

    for (y = 0; y < h; y++) {
        uint8_t *row = buf + (size_t)y * w * 2;
        for (x = 0; x < w; x += 2) {
            int b0 = (x * 8) / w;
            int b1 = ((x + 1) * 8) / w;
            row[x * 2 + 0] = BARS_Y[b0];
            row[x * 2 + 1] = BARS_CB[b0];
            row[x * 2 + 2] = BARS_Y[b1];
            row[x * 2 + 3] = BARS_CR[b0];
        }
    }

    /* moving marker band at the top, toggles every 15 frames */
    {
        int band = h / 16;
        int phase = (frame / 15) % 2;
        uint8_t v = phase ? 255 : 0;
        if (band < 1) band = 1;
        for (y = 0; y < band; y++) {
            uint8_t *row = buf + (size_t)y * w * 2;
            for (x = 0; x < w; x += 2) {
                row[x * 2 + 0] = v;
                row[x * 2 + 1] = 128;
                row[x * 2 + 2] = v;
                row[x * 2 + 3] = 128;
            }
        }
    }

}

static void fill_nv12(uint8_t *buf, int w, int h, int frame) {
    size_t ysize = (size_t)w * h;
    uint8_t *uv = buf + ysize;
    int y, x;

    for (y = 0; y < h; y++) {
        uint8_t *row = buf + (size_t)y * w;
        for (x = 0; x < w; x++) {
            row[x] = BARS_Y[(x * 8) / w];
        }
    }
    for (y = 0; y < h / 2; y++) {
        uint8_t *row = uv + (size_t)y * w;
        for (x = 0; x < w; x += 2) {
            int b = (x * 8) / w;
            row[x] = BARS_CB[b];
            row[x + 1] = BARS_CR[b];
        }
    }

    /* moving marker band at top */
    {
        int band = h / 16;
        int phase = (frame / 15) % 2;
        uint8_t v = phase ? 255 : 0;
        if (band < 1) band = 1;
        for (y = 0; y < band; y++) {
            uint8_t *row = buf + (size_t)y * w;
            for (x = 0; x < w; x++) row[x] = v;
        }
    }
}

static void fill_pattern(uint8_t *buf, int w, int h, uint32_t fourcc, int frame) {
    if (fourcc == V4L2_PIX_FMT_YUYV)
        fill_yuyv(buf, w, h, frame);
    else
        fill_nv12(buf, w, h, frame);
}

/* ---------------- v4l2 device ---------------- */

static int open_device(const char *path) {
    int fd = open(path, O_RDWR);
    struct v4l2_capability cap;
    uint32_t caps;

    if (fd < 0) {
        perror(path);
        return -1;
    }
    memset(&cap, 0, sizeof(cap));
    if (ioctl(fd, VIDIOC_QUERYCAP, &cap) < 0) {
        perror("VIDIOC_QUERYCAP");
        close(fd);
        return -1;
    }
    fprintf(stderr, "device: %s driver=%s card=%s\n", path, cap.driver, cap.card);

    caps = cap.capabilities | cap.device_caps;
    if (!(caps & (V4L2_CAP_VIDEO_OUTPUT | V4L2_CAP_VIDEO_OUTPUT_MPLANE))) {
        fprintf(stderr, "not a video output device (need V4L2_CAP_VIDEO_OUTPUT)\n");
        close(fd);
        return -1;
    }
    return fd;
}

static int setup_format(int fd, uint32_t w, uint32_t h, uint32_t fourcc,
                        uint32_t *out_sizeimage) {
    struct v4l2_format fmt;
    int type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    memset(&fmt, 0, sizeof(fmt));
    fmt.type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    fmt.fmt.pix.width = w;
    fmt.fmt.pix.height = h;
    fmt.fmt.pix.pixelformat = fourcc;
    fmt.fmt.pix.field = V4L2_FIELD_NONE;
    if (fourcc == V4L2_PIX_FMT_MJPEG) {
        fmt.fmt.pix.bytesperline = 0;
        fmt.fmt.pix.sizeimage = (uint32_t)((uint64_t)w * h * 4);
    } else {
        fmt.fmt.pix.bytesperline = (fourcc == V4L2_PIX_FMT_NV12) ? w : w * 2;
        fmt.fmt.pix.sizeimage = (uint32_t)frame_size_for(w, h, fourcc);
    }

    if (ioctl(fd, VIDIOC_S_FMT, &fmt) < 0) {
        perror("VIDIOC_S_FMT");
        return -1;
    }
    if (out_sizeimage)
        *out_sizeimage = fmt.fmt.pix.sizeimage;
    fprintf(stderr, "format: %ux%u fourcc=%.4s sizeimage=%u\n",
            fmt.fmt.pix.width, fmt.fmt.pix.height,
            (const char *)&fmt.fmt.pix.pixelformat, fmt.fmt.pix.sizeimage);

    /* Mark the loopback device "ready for capture" immediately, so that the
     * external camera HAL can enumerate formats before the first frame arrives. */
    if (ioctl(fd, VIDIOC_STREAMON, &type) < 0) {
        perror("VIDIOC_STREAMON");
        return -1;
    }
    return 0;
}

/* ---------------- io helpers ---------------- */

/* returns 1=got n bytes, 0=EOF, -1=error */
static int read_exact(int fd, uint8_t *buf, size_t n) {
    size_t off = 0;
    while (off < n && g_run) {
        ssize_t r = read(fd, buf + off, n - off);
        if (r == 0)
            return 0;
        if (r < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        off += (size_t)r;
    }
    return (off == n) ? 1 : 0;
}

static int write_frame(int fd, const uint8_t *buf, size_t n) {
    size_t off = 0;
    while (off < n) {
        ssize_t r = write(fd, buf + off, n - off);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            perror("write(v4l2)");
            return -1;
        }
        off += (size_t)r;
    }
    return 0;
}

/* ---------------- tcp listener ---------------- */

static int listen_tcp(const char *bind_addr, int port) {
    int s;
    int one = 1;
    struct sockaddr_in addr;
    struct in_addr ia;

    s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) {
        perror("socket");
        return -1;
    }
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, bind_addr, &ia) != 1) {
        fprintf(stderr, "bad bind address: %s\n", bind_addr);
        close(s);
        return -1;
    }
    addr.sin_addr = ia;

    if (bind(s, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("bind");
        close(s);
        return -1;
    }
    if (listen(s, 1) < 0) {
        perror("listen");
        close(s);
        return -1;
    }
    fprintf(stderr, "listening on %s:%d\n", bind_addr, port);
    return s;
}

/* read one frame: fixed size, or [u32 BE length][payload] when variable */
static int read_frame(int in, uint8_t *buf, size_t fixed, int variable,
                      size_t maxlen, size_t *outlen) {
    if (variable) {
        uint32_t netlen;
        int rc = read_exact(in, (uint8_t *)&netlen, 4);
        if (rc <= 0)
            return rc;
        netlen = ntohl(netlen);
        if (netlen == 0 || netlen > maxlen) {
            fprintf(stderr, "bad frame length: %u (max %zu)\n", netlen, maxlen);
            return -1;
        }
        rc = read_exact(in, buf, netlen);
        if (rc <= 0)
            return rc;
        *outlen = netlen;
        return 1;
    } else {
        int rc = read_exact(in, buf, fixed);
        if (rc <= 0)
            return rc;
        *outlen = fixed;
        return 1;
    }
}

/* ---------------- main ---------------- */

static void usage(const char *p) {
    fprintf(stderr,
        "usage: %s [options]\n"
        "  --device PATH     v4l2loopback output device (default /dev/video1)\n"
        "  --width N         frame width, even (default 640)\n"
        "  --height N        frame height, even (default 480)\n"
        "  --format FMT      yuyv | nv12 | mjpeg (default yuyv)\n"
        "  --input MODE      pattern | stdin | tcp[:PORT] (default pattern)\n"
        "  --port N          tcp port when --input tcp has no :PORT (default 8899)\n"
        "  --bind ADDR       tcp listen address (default 127.0.0.1)\n"
        "  --fps N           pattern-mode pacing (default 30)\n"
        "  --daemon          detach from terminal, log to /data/local/tmp/vcam_writer.log\n"
        "  note: mjpeg frames are variable length: u32 big-endian length + JPEG payload;\n"
        "        pattern mode is not available for mjpeg.\n",
        p);
}

int main(int argc, char **argv) {
    const char *device = "/dev/video1";
    const char *bind_addr = "127.0.0.1";
    int width = 640, height = 480, fps = 30, port = 8899;
    uint32_t fourcc = V4L2_PIX_FMT_YUYV;

    int mode = 0; /* 0=pattern, 1=stdin, 2=tcp */
    int i;
    int fd, frame_size;
    int daemon_mode = 0;
    uint8_t *frame;
    struct sigaction sa;
    unsigned long long frame_count = 0;

    for (i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--device") == 0 && i + 1 < argc)
            device = argv[++i];
        else if (strcmp(argv[i], "--width") == 0 && i + 1 < argc)
            width = atoi(argv[++i]);
        else if (strcmp(argv[i], "--height") == 0 && i + 1 < argc)
            height = atoi(argv[++i]);
        else if (strcmp(argv[i], "--format") == 0 && i + 1 < argc)
            fourcc = parse_fourcc(argv[++i]);
        else if (strcmp(argv[i], "--fps") == 0 && i + 1 < argc)
            fps = atoi(argv[++i]);
        else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc)
            port = atoi(argv[++i]);
        else if (strcmp(argv[i], "--bind") == 0 && i + 1 < argc)
            bind_addr = argv[++i];
        else if (strcmp(argv[i], "--daemon") == 0)
            daemon_mode = 1;
        else if (strcmp(argv[i], "--input") == 0 && i + 1 < argc) {
            const char *m = argv[++i];
            if (strcmp(m, "pattern") == 0)
                mode = 0;
            else if (strcmp(m, "stdin") == 0)
                mode = 1;
            else if (strcmp(m, "tcp") == 0)
                mode = 2;
            else if (strncmp(m, "tcp:", 4) == 0) {
                mode = 2;
                port = atoi(m + 4);
            } else {
                fprintf(stderr, "bad --input: %s\n", m);
                return 2;
            }
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            usage(argv[0]);
            return 0;
        } else {
            fprintf(stderr, "unknown arg: %s\n", argv[i]);
            usage(argv[0]);
            return 2;
        }
    }

    if (width <= 0 || height <= 0 || (width % 2) || (height % 2)) {
        fprintf(stderr, "width/height must be positive even numbers\n");
        return 2;
    }
    if (fps <= 0)
        fps = 30;

    int variable = (fourcc == V4L2_PIX_FMT_MJPEG);
    frame_size = (int)frame_size_for((uint32_t)width, (uint32_t)height, fourcc);
    if (!variable && frame_size <= 0) {
        fprintf(stderr, "unsupported format\n");
        return 2;
    }
    if (variable && mode == 0) {
        fprintf(stderr, "pattern mode is not supported for mjpeg\n");
        return 2;
    }
    if (variable)
        frame_size = width * height * 4; /* upper bound until S_FMT refines it */
    frame = malloc((size_t)frame_size);
    if (!frame) {
        fprintf(stderr, "out of memory\n");
        return 1;
    }

    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);

    if (daemon_mode && daemonize() < 0) {
        fprintf(stderr, "daemonize failed\n");
        free(frame);
        return 1;
    }

    print_warning();

    fd = open_device(device);
    if (fd < 0) {
        free(frame);
        return 1;
    }
    {
        uint32_t sizeimage = 0;
        if (setup_format(fd, (uint32_t)width, (uint32_t)height, fourcc,
                         &sizeimage) < 0) {
            close(fd);
            free(frame);
            return 1;
        }
        if (variable && sizeimage > (uint32_t)frame_size) {
            uint8_t *nf = realloc(frame, sizeimage);
            if (!nf) {
                fprintf(stderr, "out of memory\n");
                close(fd);
                free(frame);
                return 1;
            }
            frame = nf;
            frame_size = (int)sizeimage;
        }
    }

    fprintf(stderr, "input=%s frame_size=%d fps=%d variable=%d\n",
            mode == 0 ? "pattern" : (mode == 1 ? "stdin" : "tcp"),
            frame_size, fps, variable);

    if (mode == 0) {
        int frame_no = 0;
        struct timespec next;
        long long interval_ns = 1000000000LL / fps;

        clock_gettime(CLOCK_MONOTONIC, &next);
        while (g_run) {
            fill_pattern(frame, width, height, fourcc, frame_no);
            if (write_frame(fd, frame, (size_t)frame_size) < 0)
                break;
            frame_no++;

            next.tv_nsec += (long)(interval_ns % 1000000000LL);
            next.tv_sec += (time_t)(interval_ns / 1000000000LL);
            while (next.tv_nsec >= 1000000000L) {
                next.tv_nsec -= 1000000000L;
                next.tv_sec++;
            }
            while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next, NULL) != 0
                   && errno == EINTR && g_run) {
            }
        }
    } else if (mode == 1) {
        while (g_run) {
            size_t n = 0;
            int rc = read_frame(0, frame, (size_t)frame_size, variable,
                                (size_t)frame_size, &n);
            if (rc <= 0)
                break;
            if (write_frame(fd, frame, n) < 0)
                break;
        }
    } else {
        int lfd = listen_tcp(bind_addr, port);
        if (lfd < 0) {
            close(fd);
            free(frame);
            return 1;
        }
        int c = -1;
        while (g_run) {
            struct pollfd pfds[2];
            int nf = 0;
            int cidx = -1;
            pfds[nf].fd = lfd;
            pfds[nf].events = POLLIN;
            pfds[nf].revents = 0;
            nf++;
            if (c >= 0) {
                cidx = nf;
                pfds[nf].fd = c;
                pfds[nf].events = POLLIN;
                pfds[nf].revents = 0;
                nf++;
            }
            int pr = poll(pfds, nf, 500);
            if (pr < 0) {
                if (errno == EINTR)
                    continue;
                perror("poll");
                break;
            }
            if (pr == 0)
                continue;

            /* A newly connected client always wins: drop the old one. */
            if (pfds[0].revents & POLLIN) {
                int nc = accept(lfd, NULL, NULL);
                if (nc >= 0) {
                    if (c >= 0) {
                        fprintf(stderr, "new client connected, dropping old\n");
                        close(c);
                    } else {
                        fprintf(stderr, "client connected\n");
                    }
                    c = nc;
                    continue;
                }
            }

            if (cidx >= 0 && (pfds[cidx].revents & (POLLIN | POLLHUP | POLLERR))) {
                size_t n = 0;
                int rc = read_frame(c, frame, (size_t)frame_size, variable,
                                    (size_t)frame_size, &n);
                if (rc <= 0) {
                    fprintf(stderr, "client disconnected\n");
                    close(c);
                    c = -1;
                    continue;
                }
                if (write_frame(fd, frame, n) < 0) {
                    g_run = 0;
                    break;
                }
                if (frame_count < 5)
                    fprintf(stderr, "frame %llu len=%zu\n", frame_count, n);
                frame_count++;
            }
        }
        if (c >= 0)
            close(c);
        close(lfd);
    }

    close(fd);
    free(frame);
    fprintf(stderr, "writer stopped\n");
    return 0;
}
