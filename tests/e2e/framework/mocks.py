"""External OS boundary mocks and virtual serial PTY helpers for Duino E2E tests."""

from __future__ import annotations

import hashlib
import json
import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time
from collections.abc import Mapping
from pathlib import Path
from typing import Any

from .sandbox import DuinoSandbox

_DEV_MOCK_C_SOURCE = r"""
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#ifndef O_TMPFILE
#define O_TMPFILE 0
#endif

static const char *const MOCK_ENOENT = (const char *)-1;

static pthread_once_t g_syms_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_stream_lock = PTHREAD_MUTEX_INITIALIZER;

static DIR *(*real_opendir)(const char *name) = NULL;
static struct dirent *(*real_readdir)(DIR *dirp) = NULL;
static struct dirent64 *(*real_readdir64)(DIR *dirp) = NULL;
static int (*real_closedir)(DIR *dirp) = NULL;

static int (*real_stat)(const char *pathname, struct stat *statbuf) = NULL;
static int (*real_stat64)(const char *pathname, struct stat64 *statbuf) = NULL;
static int (*real_lstat)(const char *pathname, struct stat *statbuf) = NULL;
static int (*real_lstat64)(const char *pathname, struct stat64 *statbuf) = NULL;
static int (*real___xstat)(int ver, const char *pathname, struct stat *statbuf) = NULL;
static int (*real___xstat64)(int ver, const char *pathname, struct stat64 *statbuf) = NULL;
static int (*real___lxstat)(int ver, const char *pathname, struct stat *statbuf) = NULL;
static int (*real___lxstat64)(int ver, const char *pathname, struct stat64 *statbuf) = NULL;
static int (*real_fstatat)(int dirfd, const char *pathname, struct stat *statbuf, int flags) = NULL;
static int (*real_fstatat64)(int dirfd, const char *pathname, struct stat64 *statbuf, int flags) = NULL;
static int (*real_statx)(int dirfd, const char *pathname, int flags, unsigned int mask, struct statx *statxbuf) = NULL;

static int (*real_access)(const char *pathname, int mode) = NULL;
static int (*real_faccessat)(int dirfd, const char *pathname, int mode, int flags) = NULL;
static int (*real_open)(const char *pathname, int flags, ...) = NULL;
static int (*real_open64)(const char *pathname, int flags, ...) = NULL;
static int (*real_openat)(int dirfd, const char *pathname, int flags, ...) = NULL;
static ssize_t (*real_readlink)(const char *pathname, char *buf, size_t bufsiz) = NULL;
static ssize_t (*real_readlinkat)(int dirfd, const char *pathname, char *buf, size_t bufsiz) = NULL;

typedef struct DevStreamSlot {
    DIR *real_dir;
    DIR *mock_dir;
    int phase;
    struct dirent ent;
    struct dirent64 ent64;
    struct DevStreamSlot *next;
} DevStreamSlot;

static DevStreamSlot *g_streams = NULL;

static void load_syms(void) {
    real_opendir = (DIR *(*)(const char *))dlsym(RTLD_NEXT, "opendir");
    real_readdir = (struct dirent *(*)(DIR *))dlsym(RTLD_NEXT, "readdir");
    real_readdir64 = (struct dirent64 *(*)(DIR *))dlsym(RTLD_NEXT, "readdir64");
    real_closedir = (int (*)(DIR *))dlsym(RTLD_NEXT, "closedir");

    real_stat = (int (*)(const char *, struct stat *))dlsym(RTLD_NEXT, "stat");
    real_stat64 = (int (*)(const char *, struct stat64 *))dlsym(RTLD_NEXT, "stat64");
    real_lstat = (int (*)(const char *, struct stat *))dlsym(RTLD_NEXT, "lstat");
    real_lstat64 = (int (*)(const char *, struct stat64 *))dlsym(RTLD_NEXT, "lstat64");
    real___xstat = (int (*)(int, const char *, struct stat *))dlsym(RTLD_NEXT, "__xstat");
    real___xstat64 = (int (*)(int, const char *, struct stat64 *))dlsym(RTLD_NEXT, "__xstat64");
    real___lxstat = (int (*)(int, const char *, struct stat *))dlsym(RTLD_NEXT, "__lxstat");
    real___lxstat64 = (int (*)(int, const char *, struct stat64 *))dlsym(RTLD_NEXT, "__lxstat64");
    real_fstatat = (int (*)(int, const char *, struct stat *, int))dlsym(RTLD_NEXT, "fstatat");
    real_fstatat64 = (int (*)(int, const char *, struct stat64 *, int))dlsym(RTLD_NEXT, "fstatat64");
    real_statx = (int (*)(int, const char *, int, unsigned int, struct statx *))dlsym(RTLD_NEXT, "statx");

    real_access = (int (*)(const char *, int))dlsym(RTLD_NEXT, "access");
    real_faccessat = (int (*)(int, const char *, int, int))dlsym(RTLD_NEXT, "faccessat");
    real_open = (int (*)(const char *, int, ...))dlsym(RTLD_NEXT, "open");
    real_open64 = (int (*)(const char *, int, ...))dlsym(RTLD_NEXT, "open64");
    real_openat = (int (*)(int, const char *, int, ...))dlsym(RTLD_NEXT, "openat");
    real_readlink = (ssize_t (*)(const char *, char *, size_t))dlsym(RTLD_NEXT, "readlink");
    real_readlinkat = (ssize_t (*)(int, const char *, char *, size_t))dlsym(RTLD_NEXT, "readlinkat");
}

static inline void init_syms(void) {
    pthread_once(&g_syms_once, load_syms);
}

static inline const char *get_mock_dev_dir(void) {
    const char *v = getenv("DUINO_MOCK_DEV_DIR");
    return (v && v[0] != '\0') ? v : NULL;
}

static int is_tty_name(const char *name) {
    return (strncmp(name, "ttyUSB", 6) == 0 || strncmp(name, "ttyACM", 6) == 0);
}

static int is_dev_root(const char *name) {
    if (!name || strncmp(name, "/dev", 4) != 0) {
        return 0;
    }
    const char *p = name + 4;
    if (*p == '\0') {
        return 1;
    }
    if (*p != '/') {
        return 0;
    }
    while (*p == '/') {
        p++;
    }
    return (*p == '\0' || strcmp(p, ".") == 0);
}

static const char *resolve_tty_path(int dirfd, const char *pathname, char *out_buf, size_t out_sz) {
    const char *dev_dir = get_mock_dev_dir();
    if (!dev_dir || !pathname || !pathname[0]) {
        return NULL;
    }

    const char *base = NULL;
    if (strncmp(pathname, "/dev/", 5) == 0) {
        const char *p = pathname + 5;
        while (*p == '/') {
            p++;
        }
        if (is_tty_name(p) && strchr(p, '/') == NULL) {
            base = p;
        }
    } else if (pathname[0] != '/' && is_tty_name(pathname) && strchr(pathname, '/') == NULL) {
        if (dirfd == AT_FDCWD) {
            char cwd_buf[PATH_MAX];
            if (getcwd(cwd_buf, sizeof(cwd_buf)) != NULL && is_dev_root(cwd_buf)) {
                base = pathname;
            }
        } else {
            char fd_link[64];
            char fd_target[PATH_MAX];
            snprintf(fd_link, sizeof(fd_link), "/proc/self/fd/%d", dirfd);
            ssize_t n = real_readlink ? real_readlink(fd_link, fd_target, sizeof(fd_target) - 1) : -1;
            if (n > 0) {
                fd_target[n] = '\0';
                if (is_dev_root(fd_target)) {
                    base = pathname;
                }
            }
        }
    }

    if (!base) {
        return NULL;
    }

    int written = snprintf(out_buf, out_sz, "%s/%s", dev_dir, base);
    if (written <= 0 || (size_t)written >= out_sz) {
        return MOCK_ENOENT;
    }

    struct stat64 st;
    if (real_lstat64 && real_lstat64(out_buf, &st) == 0) {
        return out_buf;
    }
    return MOCK_ENOENT;
}

static DevStreamSlot *find_slot_locked(DIR *dirp) {
    DevStreamSlot *cur = g_streams;
    while (cur) {
        if (cur->real_dir == dirp) {
            return cur;
        }
        cur = cur->next;
    }
    return NULL;
}

DIR *opendir(const char *name) {
    init_syms();
    if (!real_opendir) {
        errno = ENOSYS;
        return NULL;
    }
    const char *dev_dir = get_mock_dev_dir();
    if (dev_dir && is_dev_root(name)) {
        DIR *rd = real_opendir(name);
        if (!rd) {
            return NULL;
        }
        DIR *md = real_opendir(dev_dir);
        DevStreamSlot *slot = (DevStreamSlot *)calloc(1, sizeof(DevStreamSlot));
        if (!slot) {
            if (md && real_closedir) {
                real_closedir(md);
            }
            if (real_closedir) {
                real_closedir(rd);
            }
            errno = ENOMEM;
            return NULL;
        }
        slot->real_dir = rd;
        slot->mock_dir = md;
        slot->phase = 0;
        pthread_mutex_lock(&g_stream_lock);
        slot->next = g_streams;
        g_streams = slot;
        pthread_mutex_unlock(&g_stream_lock);
        return rd;
    }
    return real_opendir(name);
}

struct dirent *readdir(DIR *dirp) {
    init_syms();
    if (!real_readdir) {
        errno = ENOSYS;
        return NULL;
    }
    pthread_mutex_lock(&g_stream_lock);
    DevStreamSlot *slot = find_slot_locked(dirp);
    if (!slot) {
        pthread_mutex_unlock(&g_stream_lock);
        return real_readdir(dirp);
    }

    if (slot->phase == 0) {
        for (;;) {
            struct dirent *e = real_readdir(dirp);
            if (!e) {
                slot->phase = 1;
                break;
            }
            if (is_tty_name(e->d_name)) {
                continue;
            }
            pthread_mutex_unlock(&g_stream_lock);
            return e;
        }
    }

    if (slot->phase == 1 && slot->mock_dir) {
        for (;;) {
            struct dirent *me = real_readdir(slot->mock_dir);
            if (!me) {
                break;
            }
            if (strcmp(me->d_name, ".") == 0 || strcmp(me->d_name, "..") == 0) {
                continue;
            }
            size_t copy_len = me->d_reclen;
            if (copy_len > sizeof(slot->ent)) {
                copy_len = sizeof(slot->ent);
            }
            memset(&slot->ent, 0, sizeof(slot->ent));
            memcpy(&slot->ent, me, copy_len);
            slot->ent.d_type = (me->d_type == DT_LNK) ? DT_LNK : DT_CHR;
            pthread_mutex_unlock(&g_stream_lock);
            return &slot->ent;
        }
    }

    pthread_mutex_unlock(&g_stream_lock);
    return NULL;
}

struct dirent64 *readdir64(DIR *dirp) {
    init_syms();
    if (!real_readdir64) {
        errno = ENOSYS;
        return NULL;
    }
    pthread_mutex_lock(&g_stream_lock);
    DevStreamSlot *slot = find_slot_locked(dirp);
    if (!slot) {
        pthread_mutex_unlock(&g_stream_lock);
        return real_readdir64(dirp);
    }

    if (slot->phase == 0) {
        for (;;) {
            struct dirent64 *e = real_readdir64(dirp);
            if (!e) {
                slot->phase = 1;
                break;
            }
            if (is_tty_name(e->d_name)) {
                continue;
            }
            pthread_mutex_unlock(&g_stream_lock);
            return e;
        }
    }

    if (slot->phase == 1 && slot->mock_dir) {
        for (;;) {
            struct dirent64 *me = real_readdir64(slot->mock_dir);
            if (!me) {
                break;
            }
            if (strcmp(me->d_name, ".") == 0 || strcmp(me->d_name, "..") == 0) {
                continue;
            }
            size_t copy_len = me->d_reclen;
            if (copy_len > sizeof(slot->ent64)) {
                copy_len = sizeof(slot->ent64);
            }
            memset(&slot->ent64, 0, sizeof(slot->ent64));
            memcpy(&slot->ent64, me, copy_len);
            slot->ent64.d_type = (me->d_type == DT_LNK) ? DT_LNK : DT_CHR;
            pthread_mutex_unlock(&g_stream_lock);
            return &slot->ent64;
        }
    }

    pthread_mutex_unlock(&g_stream_lock);
    return NULL;
}

int closedir(DIR *dirp) {
    init_syms();
    if (!real_closedir) {
        errno = ENOSYS;
        return -1;
    }
    DevStreamSlot *removed = NULL;
    pthread_mutex_lock(&g_stream_lock);
    DevStreamSlot **pp = &g_streams;
    while (*pp) {
        if ((*pp)->real_dir == dirp) {
            removed = *pp;
            *pp = removed->next;
            break;
        }
        pp = &((*pp)->next);
    }
    pthread_mutex_unlock(&g_stream_lock);

    if (removed) {
        if (removed->mock_dir) {
            real_closedir(removed->mock_dir);
        }
        free(removed);
    }
    return real_closedir(dirp);
}

int stat(const char *pathname, struct stat *statbuf) {
    init_syms();
    if (!real_stat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    return real_stat(target ? target : pathname, statbuf);
}

int stat64(const char *pathname, struct stat64 *statbuf) {
    init_syms();
    if (!real_stat64) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    return real_stat64(target ? target : pathname, statbuf);
}

int lstat(const char *pathname, struct stat *statbuf) {
    init_syms();
    if (!real_lstat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    return real_lstat(target ? target : pathname, statbuf);
}

int lstat64(const char *pathname, struct stat64 *statbuf) {
    init_syms();
    if (!real_lstat64) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    return real_lstat64(target ? target : pathname, statbuf);
}

int __xstat(int ver, const char *pathname, struct stat *statbuf) {
    init_syms();
    if (!real___xstat && !real_stat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    const char *use_path = target ? target : pathname;
    if (real___xstat) {
        return real___xstat(ver, use_path, statbuf);
    }
    return real_stat(use_path, statbuf);
}

int __xstat64(int ver, const char *pathname, struct stat64 *statbuf) {
    init_syms();
    if (!real___xstat64 && !real_stat64) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    const char *use_path = target ? target : pathname;
    if (real___xstat64) {
        return real___xstat64(ver, use_path, statbuf);
    }
    return real_stat64(use_path, statbuf);
}

int __lxstat(int ver, const char *pathname, struct stat *statbuf) {
    init_syms();
    if (!real___lxstat && !real_lstat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    const char *use_path = target ? target : pathname;
    if (real___lxstat) {
        return real___lxstat(ver, use_path, statbuf);
    }
    return real_lstat(use_path, statbuf);
}

int __lxstat64(int ver, const char *pathname, struct stat64 *statbuf) {
    init_syms();
    if (!real___lxstat64 && !real_lstat64) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    const char *use_path = target ? target : pathname;
    if (real___lxstat64) {
        return real___lxstat64(ver, use_path, statbuf);
    }
    return real_lstat64(use_path, statbuf);
}

int fstatat(int dirfd, const char *pathname, struct stat *statbuf, int flags) {
    init_syms();
    if (!real_fstatat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(dirfd, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    if (target) {
        return real_fstatat(AT_FDCWD, target, statbuf, flags);
    }
    return real_fstatat(dirfd, pathname, statbuf, flags);
}

int fstatat64(int dirfd, const char *pathname, struct stat64 *statbuf, int flags) {
    init_syms();
    if (!real_fstatat64) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(dirfd, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    if (target) {
        return real_fstatat64(AT_FDCWD, target, statbuf, flags);
    }
    return real_fstatat64(dirfd, pathname, statbuf, flags);
}

int statx(int dirfd, const char *pathname, int flags, unsigned int mask, struct statx *statxbuf) {
    init_syms();
    if (!real_statx) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(dirfd, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    if (target) {
        return real_statx(AT_FDCWD, target, flags, mask, statxbuf);
    }
    return real_statx(dirfd, pathname, flags, mask, statxbuf);
}

int access(const char *pathname, int mode) {
    init_syms();
    if (!real_access) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    return real_access(target ? target : pathname, mode);
}

int faccessat(int dirfd, const char *pathname, int mode, int flags) {
    init_syms();
    if (!real_faccessat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(dirfd, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    if (target) {
        return real_faccessat(AT_FDCWD, target, mode, flags);
    }
    return real_faccessat(dirfd, pathname, mode, flags);
}

int open(const char *pathname, int flags, ...) {
    init_syms();
    if (!real_open) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    const char *use_path = target ? target : pathname;
    if ((flags & O_CREAT) || (O_TMPFILE && (flags & O_TMPFILE) == O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, mode_t);
        va_end(ap);
        return real_open(use_path, flags, mode);
    }
    return real_open(use_path, flags);
}

int open64(const char *pathname, int flags, ...) {
    init_syms();
    if (!real_open64) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    const char *use_path = target ? target : pathname;
    if ((flags & O_CREAT) || (O_TMPFILE && (flags & O_TMPFILE) == O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, mode_t);
        va_end(ap);
        return real_open64(use_path, flags, mode);
    }
    return real_open64(use_path, flags);
}

int openat(int dirfd, const char *pathname, int flags, ...) {
    init_syms();
    if (!real_openat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(dirfd, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    int use_dirfd = target ? AT_FDCWD : dirfd;
    const char *use_path = target ? target : pathname;
    if ((flags & O_CREAT) || (O_TMPFILE && (flags & O_TMPFILE) == O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, mode_t);
        va_end(ap);
        return real_openat(use_dirfd, use_path, flags, mode);
    }
    return real_openat(use_dirfd, use_path, flags);
}

ssize_t readlink(const char *pathname, char *buf_out, size_t bufsiz) {
    init_syms();
    if (!real_readlink) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(AT_FDCWD, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    return real_readlink(target ? target : pathname, buf_out, bufsiz);
}

ssize_t readlinkat(int dirfd, const char *pathname, char *buf_out, size_t bufsiz) {
    init_syms();
    if (!real_readlinkat) {
        errno = ENOSYS;
        return -1;
    }
    char buf[PATH_MAX];
    const char *target = resolve_tty_path(dirfd, pathname, buf, sizeof(buf));
    if (target == MOCK_ENOENT) {
        errno = ENOENT;
        return -1;
    }
    if (target) {
        return real_readlinkat(AT_FDCWD, target, buf_out, bufsiz);
    }
    return real_readlinkat(dirfd, pathname, buf_out, bufsiz);
}
"""


def _ensure_dev_mock_so() -> Path:
    src_hash = hashlib.sha256(_DEV_MOCK_C_SOURCE.encode("utf-8")).hexdigest()[:16]
    tmp_root = Path(tempfile.gettempdir())
    so_path = tmp_root / f"duino_e2e_devmock_{os.getuid()}_{src_hash}.so"
    if so_path.exists():
        return so_path

    gcc_bin = shutil.which("gcc")
    if not gcc_bin:
        raise RuntimeError("gcc is required to compile the E2E /dev LD_PRELOAD mock library")

    c_fd, c_name = tempfile.mkstemp(prefix=".duino_devmock_", suffix=".c", dir=str(tmp_root))
    so_fd, tmp_so_name = tempfile.mkstemp(prefix=".duino_devmock_", suffix=".so", dir=str(tmp_root))
    os.close(so_fd)
    try:
        with os.fdopen(c_fd, "w", encoding="utf-8") as fh:
            fh.write(_DEV_MOCK_C_SOURCE)

        compile_env = dict(os.environ)
        compile_env.pop("LD_PRELOAD", None)
        compile_env.pop("DUINO_MOCK_DEV_DIR", None)
        proc = subprocess.run(
            [gcc_bin, "-shared", "-fPIC", "-O2", "-Wall", "-Wextra", "-Werror", c_name, "-o", tmp_so_name, "-ldl"],
            env=compile_env,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(
                f"Failed to compile dev mock shared library:\nstdout={proc.stdout}\nstderr={proc.stderr}"
            )
        os.chmod(tmp_so_name, 0o755)
        os.replace(tmp_so_name, so_path)
    finally:
        for leftover in (c_name, tmp_so_name):
            try:
                if os.path.exists(leftover):
                    os.unlink(leftover)
            except OSError:
                pass
    return so_path

BOARD_PRESETS: dict[str, dict[str, Any]] = {
    "uno": {
        "board_name": "Arduino Uno",
        "fqbn": "arduino:avr:uno",
        "chip": "ATmega328P",
        "vendor_id": "2341",
        "model_id": "0043",
        "vendor": "Arduino LLC",
        "model": "Arduino Uno",
        "serial": "757353030313519081A1",
        "mac": "",
        "features": "",
        "port": "/dev/ttyACM0",
        "core": "arduino:avr",
        "flash_max": 32256,
        "ram_max": 2048,
    },
    "avr": {
        "board_name": "Arduino Uno",
        "fqbn": "arduino:avr:uno",
        "chip": "ATmega328P",
        "vendor_id": "2341",
        "model_id": "0043",
        "vendor": "Arduino LLC",
        "model": "Arduino Uno",
        "serial": "757353030313519081A1",
        "mac": "",
        "features": "",
        "port": "/dev/ttyACM0",
        "core": "arduino:avr",
        "flash_max": 32256,
        "ram_max": 2048,
    },
    "esp32": {
        "board_name": "ESP32 Dev Module",
        "fqbn": "esp32:esp32:esp32",
        "chip": "ESP32-D0WD-V3",
        "vendor_id": "10c4",
        "model_id": "ea60",
        "vendor": "Silicon Labs",
        "model": "CP2102 USB to UART Bridge",
        "serial": "0001",
        "mac": "aa:bb:cc:dd:ee:01",
        "features": "WiFi, BT, Dual Core",
        "port": "/dev/ttyUSB0",
        "core": "esp32:esp32",
        "flash_max": 1310720,
        "ram_max": 327680,
    },
    "esp32s3": {
        "board_name": "ESP32-S3 DevKitC-1",
        "fqbn": "esp32:esp32:esp32s3:CDCOnBoot=cdc",
        "chip": "ESP32-S3",
        "vendor_id": "303a",
        "model_id": "1001",
        "vendor": "Espressif",
        "model": "USB JTAG/serial debug unit",
        "serial": "02:00:00:00:00:02",
        "mac": "02:00:00:00:00:02",
        "features": "WiFi, BLE",
        "port": "/dev/ttyACM0",
        "core": "esp32:esp32",
        "flash_max": 3342336,
        "ram_max": 327680,
    },
    "esp32c3": {
        "board_name": "ESP32-C3 Dev Module",
        "fqbn": "esp32:esp32:esp32c3:CDCOnBoot=cdc",
        "chip": "ESP32-C3",
        "vendor_id": "303a",
        "model_id": "1001",
        "vendor": "Espressif",
        "model": "ESP32-C3",
        "serial": "7c:df:a1:11:22:33",
        "mac": "7c:df:a1:11:22:33",
        "features": "WiFi, BLE",
        "port": "/dev/ttyACM0",
        "core": "esp32:esp32",
        "flash_max": 1310720,
        "ram_max": 327680,
    },
    "rpipico": {
        "board_name": "Raspberry Pi Pico",
        "fqbn": "rp2040:rp2040:rpipico",
        "chip": "RP2040",
        "vendor_id": "2e8a",
        "model_id": "000a",
        "vendor": "Raspberry Pi",
        "model": "Pico",
        "serial": "E660583883278628",
        "mac": "",
        "features": "",
        "port": "/dev/ttyACM0",
        "core": "rp2040:rp2040",
        "flash_max": 2093056,
        "ram_max": 262144,
    },
    "rp2040": {
        "board_name": "Raspberry Pi Pico",
        "fqbn": "rp2040:rp2040:rpipico",
        "chip": "RP2040",
        "vendor_id": "2e8a",
        "model_id": "000a",
        "vendor": "Raspberry Pi",
        "model": "Pico",
        "serial": "E660583883278628",
        "mac": "",
        "features": "",
        "port": "/dev/ttyACM0",
        "core": "rp2040:rp2040",
        "flash_max": 2093056,
        "ram_max": 262144,
    },
}

DEFAULT_CATALOG_BOARDS: list[dict[str, str]] = [
    {"name": "Arduino Uno", "fqbn": "arduino:avr:uno", "platform": "arduino:avr"},
    {"name": "Arduino Nano", "fqbn": "arduino:avr:nano", "platform": "arduino:avr"},
    {"name": "Arduino Mega or Mega 2560", "fqbn": "arduino:avr:mega", "platform": "arduino:avr"},
    {"name": "ESP32 Dev Module", "fqbn": "esp32:esp32:esp32", "platform": "esp32:esp32"},
    {"name": "ESP32S3 Dev Module", "fqbn": "esp32:esp32:esp32s3", "platform": "esp32:esp32"},
    {"name": "ESP32C3 Dev Module", "fqbn": "esp32:esp32:esp32c3", "platform": "esp32:esp32"},
    {"name": "Raspberry Pi Pico", "fqbn": "rp2040:rp2040:rpipico", "platform": "rp2040:rp2040"},
]

DEFAULT_REGISTRY_LIBS: list[dict[str, str]] = [
    {
        "name": "Servo",
        "version": "1.2.1",
        "author": "Michael Margolis, Arduino",
        "sentence": "Allows Arduino boards to control a variety of servo motors.",
        "paragraph": "This library can control a great number of servos with careful timing.",
        "header_name": "Servo.h",
    },
    {
        "name": "ArduinoJson",
        "version": "7.1.0",
        "author": "Benoit Blanchon",
        "sentence": "An efficient and elegant JSON library for Arduino.",
        "paragraph": "ArduinoJson supports serialization, deserialization, and MessagePack on embedded targets.",
        "header_name": "ArduinoJson.h",
    },
    {
        "name": "Adafruit NeoPixel",
        "version": "1.12.3",
        "author": "Adafruit",
        "sentence": "Arduino library for controlling single-wire-based LED pixels and strip.",
        "paragraph": "Supports WS2811, WS2812, and SK6812 addressable LED strips.",
        "header_name": "Adafruit_NeoPixel.h",
    },
    {
        "name": "PubSubClient",
        "version": "2.8.0",
        "author": "Nick O'Leary",
        "sentence": "A client library for MQTT messaging.",
        "paragraph": "Provides a lightweight MQTT client for publish/subscribe messaging.",
        "header_name": "PubSubClient.h",
    },
]


_SHIM_COMMON = '''\
#!{python_exe}
import json
import os
import sys
import tempfile
import time
from pathlib import Path

STATE_PATH = Path(os.environ.get("DUINO_MOCK_STATE", {default_state!r}))
LOG_PATH = Path(os.environ.get("DUINO_MOCK_LOG", {default_log!r}))


def load_state():
    if STATE_PATH.exists():
        return json.loads(STATE_PATH.read_text(encoding="utf-8"))
    return {{}}


def save_state(state):
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=".mock_state_", suffix=".tmp", dir=str(STATE_PATH.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(state, indent=2) + "\\n")
        os.replace(tmp_name, STATE_PATH)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def log_call(tool, argv):
    LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
    entry = {{
        "tool": tool,
        "argv": list(argv),
        "cwd": os.getcwd(),
        "timestamp": time.time(),
    }}
    with LOG_PATH.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(entry) + "\\n")


def check_failure(state, tool, subcommand=""):
    for fail in state.get("failures", []):
        if fail.get("tool") != tool:
            continue
        target_sub = fail.get("subcommand", "*")
        if target_sub == "*" or target_sub == subcommand or (subcommand and subcommand.startswith(target_sub)):
            if fail.get("stdout"):
                sys.stdout.write(fail["stdout"])
                if not fail["stdout"].endswith("\\n"):
                    sys.stdout.write("\\n")
            if fail.get("stderr"):
                sys.stderr.write(fail["stderr"])
                if not fail["stderr"].endswith("\\n"):
                    sys.stderr.write("\\n")
            sys.exit(int(fail.get("returncode", 1)))
'''

_ARDUINO_CLI_BODY = '''\
def parse_flag_value(args, names):
    for i, a in enumerate(args):
        for n in names:
            if a == n and i + 1 < len(args):
                return args[i + 1]
            if a.startswith(n + "="):
                return a.split("=", 1)[1]
    return ""


def positional_args(args):
    value_flags = {
        "--fqbn",
        "-b",
        "--port",
        "-p",
        "--format",
        "--config-file",
        "--output-dir",
        "--input-dir",
        "--build-path",
        "--build-cache-path",
        "--git-url",
        "--zip-path",
        "--additional-urls",
        "--discovery-timeout",
        "--library",
        "--libraries",
    }
    out = []
    skip = False
    for a in args:
        if skip:
            skip = False
            continue
        if a in value_flags:
            skip = True
            continue
        if a.startswith("-"):
            continue
        out.append(a)
    return out


def slugify(name):
    return "".join(ch if ch.isalnum() else "_" for ch in name).strip("_") or "lib"


def main():
    argv = sys.argv[1:]
    log_call("arduino-cli", argv)
    state = load_state()
    pos = positional_args(argv)
    sub = " ".join(pos[:2]) if len(pos) >= 2 else (pos[0] if pos else "")
    check_failure(state, "arduino-cli", sub)

    if len(pos) >= 2 and pos[0] == "board" and pos[1] == "list":
        ports = []
        for b in state.get("boards", []):
            if not b.get("connected", True):
                continue
            matching = []
            if b.get("fqbn"):
                matching.append({"name": b.get("board_name", b["fqbn"]), "fqbn": b["fqbn"]})
            ports.append({
                "port": {"address": b["port"]},
                "matching_boards": matching,
            })
        print(json.dumps({"detected_ports": ports}))
        return

    if len(pos) >= 2 and pos[0] == "board" and pos[1] == "listall":
        query = pos[2].lower() if len(pos) > 2 else ""
        boards = []
        for b in state.get("catalog_boards", []):
            if not query or query in b["name"].lower() or query in b["fqbn"].lower():
                boards.append({
                    "name": b["name"],
                    "fqbn": b["fqbn"],
                    "platform": {"metadata": {"id": b.get("platform", ":".join(b["fqbn"].split(":")[:2]))}},
                })
        print(json.dumps({"boards": boards}))
        return

    if len(pos) >= 2 and pos[0] == "core" and pos[1] == "search":
        query = pos[2].lower() if len(pos) > 2 else ""
        grouped = {}
        for b in state.get("catalog_boards", []):
            if not query or query in b["name"].lower() or query in b["fqbn"].lower():
                pid = b.get("platform", ":".join(b["fqbn"].split(":")[:2]))
                grouped.setdefault(pid, []).append({"name": b["name"], "fqbn": b["fqbn"]})
        platforms = [
            {"id": pid, "releases": {"1.0.0": {"boards": blist}}}
            for pid, blist in grouped.items()
        ]
        print(json.dumps({"platforms": platforms}))
        return

    if len(pos) >= 2 and pos[0] == "core" and pos[1] == "list":
        print("ID                  Installed Latest Name")
        for pid in state.get("installed_cores", []):
            print(f"{pid:<20}1.0.0     1.0.0  {pid} Platform")
        return

    if len(pos) >= 3 and pos[0] == "core" and pos[1] == "install":
        pid = pos[2]
        cores = state.setdefault("installed_cores", [])
        if pid not in cores:
            cores.append(pid)
            save_state(state)
        print(f"Platform {pid}@1.0.0 installed")
        return

    if len(pos) >= 2 and pos[0] == "lib" and pos[1] == "search":
        query = pos[2].lower() if len(pos) > 2 else ""
        libs = []
        for lib in state.get("registry_libs", []):
            if not query or query in lib["name"].lower() or query in lib.get("sentence", "").lower():
                libs.append({
                    "name": lib["name"],
                    "latest": {
                        "version": lib["version"],
                        "author": lib.get("author", "Unknown"),
                        "sentence": lib.get("sentence", ""),
                        "paragraph": lib.get("paragraph", lib.get("sentence", "")),
                    },
                })
        print(json.dumps({"libraries": libs}))
        return

    if len(pos) >= 2 and pos[0] == "lib" and pos[1] == "list":
        installed = []
        for lib in state.get("installed_libs", []):
            installed.append({
                "library": {
                    "name": lib["name"],
                    "version": lib["version"],
                    "install_dir": lib["install_dir"],
                }
            })
        print(json.dumps({"installed_libraries": installed}))
        return

    if len(pos) >= 3 and pos[0] == "lib" and pos[1] == "install":
        spec = pos[2]
        if "@" in spec:
            lib_name, lib_ver = spec.split("@", 1)
        else:
            lib_name = spec
            lib_ver = ""
        reg_entry = next((r for r in state.get("registry_libs", []) if r["name"] == lib_name), None)
        if not lib_ver:
            lib_ver = reg_entry["version"] if reg_entry else "1.0.0"
        libs_root = Path(state["libs_root"])
        install_dir = libs_root / slugify(lib_name)
        src_dir = install_dir / "src"
        src_dir.mkdir(parents=True, exist_ok=True)
        (install_dir / "library.properties").write_text(
            f"name={lib_name}\\nversion={lib_ver}\\n", encoding="utf-8"
        )
        header_name = (reg_entry.get("header_name") if reg_entry else None) or (slugify(lib_name) + ".h")
        header_code = (
            (reg_entry.get("header_code") if reg_entry else None)
            or f"#pragma once\\ninline int {slugify(lib_name).lower()}_ping() {{ return 1; }}\\n"
        )
        (src_dir / header_name).write_text(header_code, encoding="utf-8")
        installed = [l for l in state.get("installed_libs", []) if l["name"] != lib_name]
        installed.append({
            "name": lib_name,
            "version": lib_ver,
            "install_dir": str(install_dir),
        })
        state["installed_libs"] = installed
        save_state(state)
        print(f"Installed {lib_name}@{lib_ver}")
        return

    if len(pos) >= 3 and pos[0] == "lib" and pos[1] == "uninstall":
        lib_name = pos[2]
        installed = [l for l in state.get("installed_libs", []) if l["name"] != lib_name]
        state["installed_libs"] = installed
        save_state(state)
        print(f"Uninstalled {lib_name}")
        return

    if len(pos) >= 2 and pos[0] == "lib" and pos[1] == "upgrade":
        targets = pos[2:] if len(pos) > 2 else [l["name"] for l in state.get("installed_libs", [])]
        for lib_name in targets:
            reg_entry = next((r for r in state.get("registry_libs", []) if r["name"] == lib_name), None)
            new_ver = reg_entry["version"] if reg_entry else "1.0.1"
            for item in state.get("installed_libs", []):
                if item["name"] == lib_name:
                    item["version"] = new_ver
        save_state(state)
        print("Upgraded libraries")
        return

    if pos and pos[0] == "compile":
        fqbn = parse_flag_value(argv, ["--fqbn", "-b"])
        build_dir = Path(pos[-1]) if len(pos) > 1 else Path(".")
        ino_path = build_dir / "sketch.ino"
        asm_path = build_dir / "duino_app.S"
        c_path = build_dir / "duino_app.c"
        if not ino_path.exists():
            sys.stderr.write(f"Error: missing {ino_path}\\n")
            sys.exit(1)
        if not (asm_path.exists() or c_path.exists()):
            sys.stderr.write(f"Error: missing compiled Dlang artifact (duino_app.S or duino_app.c) in {build_dir}\\n")
            sys.exit(1)

        metrics_map = state.get("flash_metrics", {})
        base_fqbn = ":".join(fqbn.split(":")[:3]) if fqbn else ""
        m = (
            metrics_map.get(fqbn)
            or (metrics_map.get(base_fqbn) if base_fqbn else None)
            or metrics_map.get("*")
            or {
                "flash_bytes": 1536,
                "flash_max": 32256,
                "ram_bytes": 128,
                "ram_max": 2048,
            }
        )
        fb = int(m["flash_bytes"])
        fm = int(m["flash_max"])
        fp = int(round((fb * 100.0) / fm)) if fm > 0 else 0
        rb = int(m["ram_bytes"])
        rm = int(m["ram_max"])
        rp = int(round((rb * 100.0) / rm)) if rm > 0 else 0
        rf = max(0, rm - rb)
        print(f"Sketch uses {fb} bytes ({fp}%) of program storage space. Maximum is {fm} bytes.")
        print(f"Global variables use {rb} bytes ({rp}%) of dynamic memory, leaving {rf} bytes for local variables. Maximum is {rm} bytes.")
        return

    if pos and pos[0] == "upload":
        build_dir = Path(pos[-1]) if len(pos) > 1 else Path(".")
        if not (build_dir / "sketch.ino").exists():
            sys.stderr.write(f"Error: missing sketch.ino in {build_dir}\\n")
            sys.exit(1)
        print("Writing at 0x00010000... (100 %)")
        print("Hard resetting via RTS pin...")
        return

    sys.stderr.write(f"mock arduino-cli: unsupported command {argv!r}\\n")
    sys.exit(1)


if __name__ == "__main__":
    main()
'''

_UDEVADM_BODY = '''\
def main():
    argv = sys.argv[1:]
    log_call("udevadm", argv)
    state = load_state()
    check_failure(state, "udevadm", argv[0] if argv else "")

    dev = ""
    for i, a in enumerate(argv):
        if a == "-n" and i + 1 < len(argv):
            dev = argv[i + 1]
        elif a.startswith("--name="):
            dev = a.split("=", 1)[1]

    board = next(
        (b for b in state.get("boards", []) if b.get("connected", True) and b.get("port") == dev),
        None,
    )
    if board is None:
        mount = next((m for m in state.get("mounts", []) if f"/dev/{m.get('name', '')}" == dev), None)
        if mount is None:
            sys.stderr.write(f"Unknown device {dev}\\n")
            sys.exit(1)
        print(f"ID_VENDOR_ID={mount.get('vendor_id', '')}")
        print(f"ID_MODEL_ID={mount.get('model_id', '')}")
        print(f"ID_SERIAL_SHORT={mount.get('serial', '')}")
        return

    vendor = board.get("vendor", "")
    model = board.get("model", "")
    print(f"ID_VENDOR_ID={board.get('vendor_id', '')}")
    print(f"ID_MODEL_ID={board.get('model_id', '')}")
    print(f"ID_VENDOR_ENC={vendor.replace(' ', '\\\\x20')}")
    print(f"ID_MODEL_ENC={model.replace(' ', '\\\\x20')}")
    print(f"ID_VENDOR={vendor.replace(' ', '_')}")
    print(f"ID_MODEL={model.replace(' ', '_')}")
    print(f"ID_SERIAL_SHORT={board.get('serial', '')}")


if __name__ == "__main__":
    main()
'''

_LSBLK_BODY = '''\
def main():
    argv = sys.argv[1:]
    log_call("lsblk", argv)
    state = load_state()
    check_failure(state, "lsblk", "")
    devices = []
    for m in state.get("mounts", []):
        devices.append({
            "name": m.get("name", "sda1"),
            "label": m.get("label"),
            "mountpoint": m.get("mountpoint"),
        })
    print(json.dumps({"blockdevices": devices}))


if __name__ == "__main__":
    main()
'''

_ESPTOOL_BODY = '''\
def main():
    argv = sys.argv[1:]
    log_call("esptool", argv)
    state = load_state()
    sub = "chip-id" if "chip-id" in argv else ""
    check_failure(state, "esptool", sub)

    port = ""
    for i, a in enumerate(argv):
        if a == "--port" and i + 1 < len(argv):
            port = argv[i + 1]
        elif a.startswith("--port="):
            port = a.split("=", 1)[1]

    board = next(
        (b for b in state.get("boards", []) if b.get("connected", True) and b.get("port") == port),
        None,
    )
    if board is None or not (board.get("mac") or "esp" in board.get("chip", "").lower()):
        sys.stderr.write(f"A fatal error occurred: Could not open {port}\\n")
        sys.exit(2)

    if board.get("chip"):
        print(f"Chip type: {board['chip']}")
    if board.get("features"):
        print(f"Features: {board['features']}")
    if board.get("mac"):
        print(f"MAC: {board['mac']}")


if __name__ == "__main__":
    main()
'''

_GIT_BODY = '''\
import subprocess

def extract_git_subcommand(argv):
    value_flags = {
        "-C",
        "-c",
        "--git-dir",
        "--work-tree",
        "--namespace",
        "--super-prefix",
        "--exec-path",
    }
    skip_next = False
    for a in argv:
        if skip_next:
            skip_next = False
            continue
        if a in value_flags:
            skip_next = True
            continue
        if a.startswith("-"):
            continue
        return a
    return ""

def main():
    argv = sys.argv[1:]
    log_call("git", argv)
    state = load_state()
    sub = extract_git_subcommand(argv)
    check_failure(state, "git", sub)
    real_git = state.get("real_git") or "/usr/bin/git"
    proc = subprocess.run([real_git, *argv])
    sys.exit(proc.returncode)


if __name__ == "__main__":
    main()
'''

_HYPRCTL_BODY = '''\
def main():
    argv = sys.argv[1:]
    log_call("hyprctl", argv)
    state = load_state()
    check_failure(state, "hyprctl", " ".join(argv))
    print(json.dumps({"option": "decoration:rounding", "int": int(state.get("hypr_rounding", 8))}))


if __name__ == "__main__":
    main()
'''

_XDG_OPEN_BODY = '''\
def main():
    argv = sys.argv[1:]
    log_call("xdg-open", argv)
    state = load_state()
    check_failure(state, "xdg-open", "")
    sys.exit(0)


if __name__ == "__main__":
    main()
'''


def _find_real_git(exclude_dir: Path) -> str:
    exclude_resolved = str(exclude_dir.resolve())
    path_parts = [
        p for p in os.environ.get("PATH", "").split(os.pathsep)
        if p and str(Path(p).resolve()) != exclude_resolved
    ]
    found = shutil.which("git", path=os.pathsep.join(path_parts))
    return found or "/usr/bin/git"


class HardwareMockEnv:
    """Manages sandboxed external OS boundary shims, state JSON, call logs, and PTYs."""

    def __init__(self, sandbox: DuinoSandbox) -> None:
        self.sandbox = sandbox
        self.state_path = sandbox.root / "mock_state.json"
        self.log_path = sandbox.root / "mock_calls.jsonl"
        self.libs_root = sandbox.root / "arduino_libs"
        self.libs_root.mkdir(parents=True, exist_ok=True)
        self.dev_dir = sandbox.root / "dev"
        self.dev_dir.mkdir(parents=True, exist_ok=True)
        self.real_git = _find_real_git(sandbox.mock_bin_dir)
        self._pty_masters: set[int] = set()
        self._dev_mock_so = _ensure_dev_mock_so()

        sandbox.env["DUINO_MOCK_STATE"] = str(self.state_path)
        sandbox.env["DUINO_MOCK_LOG"] = str(self.log_path)
        sandbox.env["DUINO_MOCK_DEV_DIR"] = str(self.dev_dir)
        so_str = str(self._dev_mock_so)
        existing_preload = sandbox.env.get("LD_PRELOAD", "").strip()
        if existing_preload:
            parts = [p for p in existing_preload.split(os.pathsep) if p and p != so_str]
            sandbox.env["LD_PRELOAD"] = os.pathsep.join([so_str, *parts])
        else:
            sandbox.env["LD_PRELOAD"] = so_str
        sandbox.register_cleanup(self.close_all_ptys)

        initial_state: dict[str, Any] = {
            "boards": [],
            "mounts": [],
            "installed_cores": ["arduino:avr"],
            "installed_libs": [],
            "registry_libs": list(DEFAULT_REGISTRY_LIBS),
            "catalog_boards": list(DEFAULT_CATALOG_BOARDS),
            "flash_metrics": {
                "*": {
                    "flash_bytes": 1536,
                    "flash_max": 32256,
                    "ram_bytes": 128,
                    "ram_max": 2048,
                }
            },
            "failures": [],
            "libs_root": str(self.libs_root),
            "real_git": self.real_git,
            "hypr_rounding": 8,
        }
        self._write_state(initial_state)
        self._install_shims()

    def _read_state(self) -> dict[str, Any]:
        return json.loads(self.state_path.read_text(encoding="utf-8"))

    def _sync_dev_dir(self, state: dict[str, Any]) -> None:
        self.dev_dir.mkdir(parents=True, exist_ok=True)
        desired: dict[str, str | None] = {}
        for b in state.get("boards", []):
            if not b.get("connected", True):
                continue
            port = str(b.get("port", ""))
            p = Path(port)
            if str(p.parent) == "/dev" and (p.name.startswith("ttyACM") or p.name.startswith("ttyUSB")):
                pty_slave = b.get("pty_slave")
                desired[p.name] = str(pty_slave) if pty_slave else None

        for existing in list(self.dev_dir.iterdir()):
            if existing.name not in desired:
                try:
                    existing.unlink()
                except OSError:
                    pass

        for name, pty_slave in desired.items():
            entry_path = self.dev_dir / name
            if pty_slave:
                if entry_path.is_symlink():
                    try:
                        if os.readlink(entry_path) == pty_slave:
                            continue
                    except OSError:
                        pass
                    entry_path.unlink()
                elif entry_path.exists():
                    entry_path.unlink()
                entry_path.symlink_to(pty_slave)
            else:
                if entry_path.is_symlink():
                    entry_path.unlink()
                if not entry_path.exists():
                    entry_path.touch()

    def _write_state(self, state: dict[str, Any]) -> None:
        self._sync_dev_dir(state)
        payload = json.dumps(state, indent=2) + "\n"
        fd, tmp_name = tempfile.mkstemp(
            prefix=".mock_state_", suffix=".tmp", dir=str(self.state_path.parent)
        )
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(payload)
            os.replace(tmp_name, self.state_path)
        except BaseException:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise

    def _write_shim(self, name: str, body: str) -> Path:
        header = _SHIM_COMMON.format(
            python_exe=sys.executable,
            default_state=str(self.state_path),
            default_log=str(self.log_path),
        )
        shim_path = self.sandbox.mock_bin_dir / name
        shim_path.write_text(header + "\n" + body, encoding="utf-8")
        shim_path.chmod(0o755)
        return shim_path

    def _install_shims(self) -> None:
        self._write_shim("arduino-cli", _ARDUINO_CLI_BODY)
        self._write_shim("udevadm", _UDEVADM_BODY)
        self._write_shim("lsblk", _LSBLK_BODY)
        esptool_path = self._write_shim("esptool", _ESPTOOL_BODY)
        esptool_py = self.sandbox.mock_bin_dir / "esptool.py"
        if esptool_py.exists() or esptool_py.is_symlink():
            esptool_py.unlink()
        esptool_py.symlink_to(esptool_path.name)
        self._write_shim("git", _GIT_BODY)
        self._write_shim("hyprctl", _HYPRCTL_BODY)
        self._write_shim("xdg-open", _XDG_OPEN_BODY)

    # --- Board & Hardware State Control ---

    def add_board(self, preset: str = "uno", **overrides: Any) -> dict[str, Any]:
        if preset not in BOARD_PRESETS:
            raise ValueError(f"Unknown board preset {preset!r}; valid: {sorted(BOARD_PRESETS)}")
        board = dict(BOARD_PRESETS[preset])
        board["connected"] = True
        board.update(overrides)
        state = self._read_state()
        boards = [b for b in state["boards"] if b["port"] != board["port"]]
        boards.append(board)
        state["boards"] = boards
        core = board.get("core")
        if core and core not in state["installed_cores"] and board.get("connected", True):
            state["installed_cores"].append(core)
        self._write_state(state)
        return board

    def connect_board(self, preset: str = "uno", **overrides: Any) -> dict[str, Any]:
        return self.add_board(preset=preset, **overrides)

    def disconnect_board(self, port: str | None = None) -> None:
        state = self._read_state()
        if port is None:
            state["boards"] = []
        else:
            state["boards"] = [b for b in state["boards"] if b["port"] != port]
        self._write_state(state)

    def disconnect_all(self) -> None:
        self.disconnect_board(port=None)

    def set_board_mac(self, port: str, mac: str) -> None:
        state = self._read_state()
        for b in state["boards"]:
            if b["port"] == port:
                b["mac"] = mac
        self._write_state(state)

    def set_board_serial(self, port: str, serial: str) -> None:
        state = self._read_state()
        for b in state["boards"]:
            if b["port"] == port:
                b["serial"] = serial
        self._write_state(state)

    def add_mount(
        self,
        mountpoint: Path | str,
        label: str = "CIRCUITPY",
        name: str = "sda1",
        serial: str = "",
        vendor_id: str = "",
        model_id: str = "",
    ) -> dict[str, Any]:
        state = self._read_state()
        entry = {
            "name": name,
            "label": label,
            "mountpoint": str(mountpoint),
            "serial": serial,
            "vendor_id": vendor_id,
            "model_id": model_id,
        }
        mounts = [m for m in state["mounts"] if m["name"] != name]
        mounts.append(entry)
        state["mounts"] = mounts
        self._write_state(state)
        return entry

    def set_flash_metrics(
        self,
        fqbn: str = "*",
        flash_bytes: int = 1536,
        flash_max: int = 32256,
        ram_bytes: int = 128,
        ram_max: int = 2048,
    ) -> None:
        state = self._read_state()
        state.setdefault("flash_metrics", {})[fqbn] = {
            "flash_bytes": int(flash_bytes),
            "flash_max": int(flash_max),
            "ram_bytes": int(ram_bytes),
            "ram_max": int(ram_max),
        }
        self._write_state(state)

    def set_installed_cores(self, cores: list[str]) -> None:
        state = self._read_state()
        state["installed_cores"] = list(cores)
        self._write_state(state)

    def add_registry_lib(
        self,
        name: str,
        version: str = "1.0.0",
        sentence: str = "",
        header_name: str | None = None,
        header_code: str | None = None,
        author: str = "DuinoMock",
        paragraph: str = "",
    ) -> None:
        state = self._read_state()
        libs = [l for l in state["registry_libs"] if l["name"] != name]
        desc = sentence or f"Mock library {name}"
        entry: dict[str, str] = {
            "name": name,
            "version": version,
            "author": author,
            "sentence": desc,
            "paragraph": paragraph or desc,
        }
        if header_name:
            entry["header_name"] = header_name
        if header_code:
            entry["header_code"] = header_code
        libs.append(entry)
        state["registry_libs"] = libs
        self._write_state(state)

    def install_lib(
        self,
        name: str,
        version: str = "1.0.0",
        header_name: str | None = None,
        header_code: str | None = None,
    ) -> Path:
        slug = "".join(ch if ch.isalnum() else "_" for ch in name).strip("_") or "lib"
        install_dir = self.libs_root / slug
        src_dir = install_dir / "src"
        src_dir.mkdir(parents=True, exist_ok=True)
        (install_dir / "library.properties").write_text(
            f"name={name}\nversion={version}\n", encoding="utf-8"
        )
        hdr = header_name or f"{slug}.h"
        code = header_code or f"#pragma once\ninline int {slug.lower()}_ping() {{ return 1; }}\n"
        (src_dir / hdr).write_text(code, encoding="utf-8")

        state = self._read_state()
        installed = [l for l in state["installed_libs"] if l["name"] != name]
        installed.append({
            "name": name,
            "version": version,
            "install_dir": str(install_dir),
        })
        state["installed_libs"] = installed
        self._write_state(state)
        return install_dir

    # --- Failure Injection & Call Inspection ---

    def inject_failure(
        self,
        tool: str,
        subcommand: str = "*",
        returncode: int = 1,
        stderr: str = "Injected mock failure",
        stdout: str = "",
    ) -> None:
        state = self._read_state()
        state.setdefault("failures", []).append({
            "tool": tool,
            "subcommand": subcommand,
            "returncode": int(returncode),
            "stderr": stderr,
            "stdout": stdout,
        })
        self._write_state(state)

    def clear_failures(self) -> None:
        state = self._read_state()
        state["failures"] = []
        self._write_state(state)

    def get_calls(self, tool: str | None = None) -> list[dict[str, Any]]:
        if not self.log_path.exists():
            return []
        records: list[dict[str, Any]] = []
        for line in self.log_path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line:
                continue
            entry = json.loads(line)
            if tool is None or entry.get("tool") == tool:
                records.append(entry)
        return records

    def clear_calls(self) -> None:
        if self.log_path.exists():
            self.log_path.unlink()

    # --- Local Bare Git Repos ---

    def create_bare_git_repo(
        self,
        name: str,
        files: Mapping[str, str] | None = None,
        tag: str | None = None,
    ) -> Path:
        bare_path = self.sandbox.repos_dir / f"{name}.git"
        if bare_path.exists():
            shutil.rmtree(bare_path)

        with tempfile.TemporaryDirectory(prefix="duino_git_work_") as tmp_work:
            work = Path(tmp_work)
            default_files = {
                "library.properties": f"name={name}\nversion=1.0.0\nauthor=DuinoTest\n",
                f"src/{name}.h": f"#pragma once\ninline int {name.lower()}_ok() {{ return 42; }}\n",
            }
            payload = dict(files) if files is not None else default_files
            for rel, content in payload.items():
                fp = work / rel
                fp.parent.mkdir(parents=True, exist_ok=True)
                fp.write_text(content, encoding="utf-8")

            git_env = {
                **self.sandbox.env,
                "GIT_AUTHOR_NAME": "Duino Test",
                "GIT_AUTHOR_EMAIL": "test@duino.local",
                "GIT_COMMITTER_NAME": "Duino Test",
                "GIT_COMMITTER_EMAIL": "test@duino.local",
            }
            subprocess.run([self.real_git, "init", "-b", "main"], cwd=work, env=git_env, check=True, capture_output=True)
            subprocess.run([self.real_git, "add", "."], cwd=work, env=git_env, check=True, capture_output=True)
            subprocess.run([self.real_git, "commit", "-m", "Initial commit"], cwd=work, env=git_env, check=True, capture_output=True)
            if tag:
                subprocess.run([self.real_git, "tag", tag], cwd=work, env=git_env, check=True, capture_output=True)
            subprocess.run(
                [self.real_git, "clone", "--bare", str(work), str(bare_path)],
                env=git_env,
                check=True,
                capture_output=True,
            )
        return bare_path

    # --- Virtual Serial PTYs ---

    def create_pty(self) -> tuple[int, str]:
        master_fd, slave_fd = pty.openpty()
        slave_path = os.ttyname(slave_fd)
        os.close(slave_fd)
        self._pty_masters.add(master_fd)
        return master_fd, slave_path

    def write_pty(self, master_fd: int, data: bytes | str) -> int:
        raw = data.encode("utf-8") if isinstance(data, str) else data
        return os.write(master_fd, raw)

    def read_pty(self, master_fd: int, timeout_s: float = 0.5, max_bytes: int = 4096) -> bytes:
        deadline = time.monotonic() + timeout_s
        chunks: list[bytes] = []
        while True:
            remaining = max(0.0, deadline - time.monotonic())
            rlist, _, _ = select.select([master_fd], [], [], remaining)
            if not rlist:
                break
            try:
                chunk = os.read(master_fd, max_bytes)
            except OSError:
                break
            if not chunk:
                break
            chunks.append(chunk)
            if len(b"".join(chunks)) >= max_bytes:
                break
        return b"".join(chunks)

    def close_pty(self, master_fd: int) -> None:
        if master_fd in self._pty_masters:
            self._pty_masters.discard(master_fd)
        try:
            os.close(master_fd)
        except OSError:
            pass

    def close_all_ptys(self) -> None:
        for fd in list(self._pty_masters):
            self.close_pty(fd)
