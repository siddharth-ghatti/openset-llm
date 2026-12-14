// ptq1-drop.h: once a PTQ1_0 weight has been repacked into panels, the ternary path never reads its GGUF bytes again.
// GGML_PTQ1_DROP (default 1; 0 = off) then gives the source pages back with madvise(MADV_DONTNEED), but only when they
// lie in a read-only, shared, file-backed mapping (llama.cpp's model mmap). There, DONTNEED only unmaps clean page-cache
// pages; any later read refaults the same bytes from the file, so no reader can ever see different data. Anonymous
// memory (--no-mmap, copied tensors) is left alone, with one exception the caller vouches for (anon_ok): X1's draft
// head, a private copy of 65k rows of the output head that only ever feeds this matmul (if anything else read it, it
// would see zeros, which could only change draft proposals, never the verified output). Pages shared with a
// neighbouring tensor are kept (the range is rounded inward). Outputs unchanged by construction.
// macOS: the same call only deactivates the pages of a file-backed mapping (see ptq1d_drop); nothing is discarded.
// Windows: the pages of the mapped model file leave the working set (VirtualUnlock); nothing is discarded.
// GGML_PTQ1_DROP=2 logs each drop to stderr.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#if defined(__linux__)
#include <unistd.h>
#include <sys/mman.h>
#elif defined(__APPLE__)
#include <unistd.h>
#include <sys/mman.h>
#include <libproc.h>
#elif defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

static int ptq1d_on_cache = -1;
static inline int ptq1d_on(void) {
    if (ptq1d_on_cache < 0) { const char * s = getenv("GGML_PTQ1_DROP"); ptq1d_on_cache = s ? atoi(s) : 1; }
    return ptq1d_on_cache;
}

#if defined(__linux__)
// 1 if [a, b) lies inside one mapping that is readable, not writable, shared and backed by a file (inode != 0);
// 2 if it lies inside one private anonymous mapping (no path); 0 otherwise
static inline int ptq1d_kind(uintptr_t a, uintptr_t b) {
    FILE * f = fopen("/proc/self/maps", "r");
    if (!f) return 0;
    char line[512]; int ok = 0;
    while (fgets(line, sizeof line, f)) {
        unsigned long lo, hi, off, ino; char perm[8], dev[32]; int n = 0;
        if (sscanf(line, "%lx-%lx %7s %lx %31s %lu %n", &lo, &hi, perm, &off, dev, &ino, &n) != 6) continue;
        if (a >= lo && a < hi) {
            if (b > hi) break;
            if (ino != 0 && perm[0] == 'r' && perm[1] == '-' && perm[3] == 's') ok = 1;
            else if (ino == 0 && perm[3] == 'p' && (line[n] == '\n' || line[n] == '\0')) ok = 2;
            break;
        }
    }
    fclose(f);
    return ok;
}
#endif

static inline void ptq1d_drop(const void * p, size_t n, int anon_ok) {
#if defined(__linux__)
    if (!p || !n || !ptq1d_on()) return;
    const uintptr_t pg = (uintptr_t) sysconf(_SC_PAGESIZE);
    const uintptr_t a = ((uintptr_t) p + pg - 1) & ~(pg - 1), b = ((uintptr_t) p + n) & ~(pg - 1);
    if (b <= a) return;
    const int kind = ptq1d_kind((uintptr_t) p, (uintptr_t) p + n);
    if (kind != 1 && !(kind == 2 && anon_ok)) return;
    const int rc = madvise((void *) a, b - a, MADV_DONTNEED);
    if (ptq1d_on() >= 2) fprintf(stderr, "ptq1 drop: %zu KiB %s source pages at %p (rc %d)\n", (size_t) (b - a) >> 10,
                                 kind == 1 ? "file" : "anon", p, rc);
#elif defined(__APPLE__)
    // macOS: MADV_DONTNEED never discards data here, it only moves the pages to the inactive queue, where clean
    // file pages are the first to be reclaimed. Without it the GGUF copy and the repacked copy of the weights compete
    // for RAM and a 16 GB machine swaps. Only for a file-backed mapping (the model mmap); anonymous memory is left alone.
    (void) anon_ok;
    if (!p || !n || !ptq1d_on()) return;
    const uintptr_t pg = (uintptr_t) sysconf(_SC_PAGESIZE);
    const uintptr_t a = ((uintptr_t) p + pg - 1) & ~(pg - 1), b = ((uintptr_t) p + n) & ~(pg - 1);
    if (b <= a) return;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_regionfilename(getpid(), (uint64_t) a, path, sizeof path) <= 0) return;
    const int rc = madvise((void *) a, b - a, MADV_DONTNEED);
    if (ptq1d_on() >= 2) fprintf(stderr, "ptq1 drop: %zu KiB file source pages at %p (rc %d)\n", (size_t) (b - a) >> 10, p, rc);
#elif defined(_WIN32)
    // Windows: the model is a read-only view of a mapped file (MEM_MAPPED). VirtualUnlock on pages that are not locked
    // takes them out of the working set; they stay in the file cache and are read back if anything touches them, so
    // no data is discarded. Without it the mapped file and the repacked copy both count against RAM. Private memory
    // is left alone: Windows has no call that hands it back and reads as zeros afterwards.
    (void) anon_ok;
    if (!p || !n || !ptq1d_on()) return;
    SYSTEM_INFO si; GetSystemInfo(&si);
    const uintptr_t pg = (uintptr_t) si.dwPageSize;
    const uintptr_t a = ((uintptr_t) p + pg - 1) & ~(pg - 1), b = ((uintptr_t) p + n) & ~(pg - 1);
    if (b <= a) return;
    MEMORY_BASIC_INFORMATION mbi;
    if (VirtualQuery((LPCVOID) a, &mbi, sizeof mbi) != sizeof mbi) return;
    if (mbi.Type != MEM_MAPPED || mbi.State != MEM_COMMIT || mbi.Protect != PAGE_READONLY) return;
    if ((uintptr_t) mbi.BaseAddress + mbi.RegionSize < b) return;       // the range must lie inside this one view
    const BOOL rc = VirtualUnlock((LPVOID) a, b - a);                   // "fails" with ERROR_NOT_LOCKED: that is the trim
    if (ptq1d_on() >= 2) fprintf(stderr, "ptq1 drop: %zu KiB file source pages at %p (rc %d, error %lu)\n", (size_t) (b - a) >> 10, p,
                                 (int) rc, (unsigned long) GetLastError());
#else
    (void) p; (void) n; (void) anon_ok;
#endif
}
