// ptq1-os.h: the few operating-system services the kernels use (a mutex, aligned memory, a monotonic clock), so the
// same sources build on Linux, macOS and Windows. Nothing here changes what a kernel computes.
//
// Windows is built with clang (llvm-mingw): the kernels use GNU builtins (__atomic_*, __thread, __attribute__) and
// the feature macros clang sets (__FMA__, __F16C__), which MSVC does not provide. Three things differ there:
//   - <pthread.h> must not be included: ggml-cpu.c declares its own pthread_t / pthread_create on _WIN32, and the
//     real header collides with them. The kernels only need a mutex, so it is an SRWLOCK (zero-initialized, no setup).
//   - aligned_alloc does not exist in the Windows C runtime. _aligned_malloc takes (size, alignment), the reverse of
//     C11, and its memory must go back through _aligned_free: free() on it corrupts the heap.
//   - clock_gettime needs winpthreads; QueryPerformanceCounter does not.
#pragma once
#include <stdlib.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <malloc.h>

typedef SRWLOCK ptq1_mutex;
#define PTQ1_MUTEX_INIT SRWLOCK_INIT
static inline void ptq1_lock(ptq1_mutex * m)   { AcquireSRWLockExclusive(m); }
static inline void ptq1_unlock(ptq1_mutex * m) { ReleaseSRWLockExclusive(m); }

#define ptq1_aligned_alloc(alignment, size) _aligned_malloc((size), (alignment))
#define ptq1_aligned_free(p) _aligned_free(p)

static inline double ptq1_now(void) {   // seconds, monotonic
    LARGE_INTEGER f, c; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c);
    return (double) c.QuadPart / (double) f.QuadPart;
}

#else
#include <pthread.h>
#include <time.h>

typedef pthread_mutex_t ptq1_mutex;
#define PTQ1_MUTEX_INIT PTHREAD_MUTEX_INITIALIZER
static inline void ptq1_lock(ptq1_mutex * m)   { pthread_mutex_lock(m); }
static inline void ptq1_unlock(ptq1_mutex * m) { pthread_mutex_unlock(m); }

// macros, so a test that wraps aligned_alloc / free to count allocations still sees these calls
#define ptq1_aligned_alloc(alignment, size) aligned_alloc((alignment), (size))
#define ptq1_aligned_free(p) free(p)

static inline double ptq1_now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
#endif
