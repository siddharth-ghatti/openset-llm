// cpuflags.c: print this x86-64 CPU's feature flags under the names Linux uses in /proc/cpuinfo, on one line.
// Windows has no /proc/cpuinfo, so install.ps1 and serve.ps1 run this instead and then take exactly the decisions
// install.sh and serve take from the same names. `cpuflags --name` prints the processor's brand string.
//   clang -O2 tools/cpuflags.c -o cpuflags.exe      (GCC or clang; it uses <cpuid.h>)
// A flag is printed only when the operating system also saves the registers it needs (XGETBV), as Linux does:
// a CPU with AVX-512 under an OS that has it switched off must not be given AVX-512 code.
#include <stdio.h>
#include <string.h>

#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>

static unsigned long long xcr0(void) {
    unsigned eax, edx;
    __asm__ volatile(".byte 0x0f, 0x01, 0xd0" : "=a"(eax), "=d"(edx) : "c"(0));   // xgetbv
    return ((unsigned long long) edx << 32) | eax;
}

int main(int argc, char ** argv) {
    unsigned a, b, c, d, max;
    if (argc > 1 && strcmp(argv[1], "--name") == 0) {
        char name[49]; memset(name, 0, sizeof name);
        __cpuid(0x80000000u, max, b, c, d);
        if (max >= 0x80000004u)
            for (unsigned i = 0; i < 3; ++i) {
                __cpuid(0x80000002u + i, a, b, c, d);
                memcpy(name + 16 * i, &a, 4); memcpy(name + 16 * i + 4, &b, 4);
                memcpy(name + 16 * i + 8, &c, 4); memcpy(name + 16 * i + 12, &d, 4);
            }
        const char * p = name; while (*p == ' ') ++p;
        puts(*p ? p : "x86-64 CPU");
        return 0;
    }
    __cpuid(0, max, b, c, d);
    __cpuid(1, a, b, c, d);
    const unsigned c1 = c;
    const int osxsave = (c1 >> 27) & 1;
    const unsigned long long x = osxsave ? xcr0() : 0;
    const int ymm = (x & 0x6) == 0x6;             // XMM and YMM state saved
    const int zmm = ymm && (x & 0xe0) == 0xe0;    // opmask, ZMM0-15 upper halves, ZMM16-31
    unsigned b7 = 0, c7 = 0, a71 = 0;
    if (max >= 7) {
        __cpuid_count(7, 0, a, b7, c7, d);
        if (a >= 1) { unsigned bb, cc, dd; __cpuid_count(7, 1, a71, bb, cc, dd); }
    }
#define FLAG(cond, name) do { if (cond) fputs(name " ", stdout); } while (0)
    FLAG((c1 >> 0) & 1, "pni");      FLAG((c1 >> 9) & 1, "ssse3");
    FLAG((c1 >> 19) & 1, "sse4_1");  FLAG((c1 >> 20) & 1, "sse4_2");   FLAG((c1 >> 23) & 1, "popcnt");
    FLAG(ymm && ((c1 >> 28) & 1), "avx");
    FLAG(ymm && ((c1 >> 29) & 1), "f16c");
    FLAG(ymm && ((c1 >> 12) & 1), "fma");
    FLAG(ymm && ((b7 >> 5) & 1), "avx2");
    FLAG((b7 >> 8) & 1, "bmi2");
    FLAG(ymm && ((a71 >> 4) & 1), "avx_vnni");
    FLAG(zmm && ((b7 >> 16) & 1), "avx512f");
    FLAG(zmm && ((b7 >> 17) & 1), "avx512dq");
    FLAG(zmm && ((b7 >> 30) & 1), "avx512bw");
    FLAG(zmm && ((b7 >> 31) & 1), "avx512vl");
    FLAG(zmm && ((c7 >> 1) & 1), "avx512vbmi");
    FLAG(zmm && ((c7 >> 11) & 1), "avx512_vnni");
    putchar('\n');
    return 0;
}
#else
int main(int argc, char ** argv) {
    if (argc > 1 && strcmp(argv[1], "--name") == 0) puts("not an x86 CPU");
    else putchar('\n');
    return 0;
}
#endif
