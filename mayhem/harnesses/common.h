// Shared helpers for the gpt4all backend harnesses.
#pragma once
#include <climits>
#include <cstdlib>
#include <cstring>
#include <libgen.h>
#include <string>
#include <unistd.h>

#include "llmodel_c.h"

// libllmodel dlopens libllamamodel-mainline-<variant>.so from its implementation search path
// (default "."). build.sh ships the implementation libraries beside the harness binary, so point
// the search path at the directory of /proc/self/exe.
static inline void gpt4all_set_impl_path()
{
    char buf[PATH_MAX];
    ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
    if (n <= 0)
        return;
    buf[n] = '\0';
    llmodel_set_implementation_search_path(dirname(buf));
}

// Write data to a fresh scratch file under $TMPDIR with the given suffix; returns its path or "".
static inline std::string gpt4all_write_tmp(const uint8_t *data, size_t size, const char *suffix)
{
    const char *tmp = getenv("TMPDIR");
    std::string tmpl = std::string(tmp && *tmp ? tmp : "/tmp") + "/gpt4all-fuzz-XXXXXX" + suffix;
    int fd = mkstemps(tmpl.data(), (int)strlen(suffix));
    if (fd < 0)
        return "";
    size_t off = 0;
    while (off < size) {
        ssize_t w = write(fd, data + off, size - off);
        if (w <= 0) { close(fd); unlink(tmpl.c_str()); return ""; }
        off += (size_t)w;
    }
    close(fd);
    return tmpl;
}
