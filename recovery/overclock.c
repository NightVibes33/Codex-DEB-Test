/*
 * overclock.c - GPU Overclock Tool for iPhone 6s (A9 S8000)
 *
 * Uses libkrw to perform kernel R/W on PMGR registers.
 * Based on OrchardLinux A9 GPU overclock research.
 *
 * GPU stock P-states from device tree:
 *   P0: OFF     (500 mV)
 *   P1: 340 MHz (715 mV)
 *   P2: 474 MHz (781 mV)
 *   P3: 550 MHz (800 mV)
 *   P4: 720 MHz (915 mV)
 *
 * Target: Add P5 at 900 MHz using Apple's PLL descriptor
 * Memory clock boost: PMGR+0x68000 state 13
 *
 * Usage: overclock [--info | --gpu <freq_mhz> | --memclk | --all]
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <dlfcn.h>

/* libkrw function pointers - dynamically loaded */
typedef int (*kbase_fn)(uint64_t *addr);
typedef int (*kread_fn)(uint64_t from, void *to, size_t len);
typedef int (*kwrite_fn)(void *from, uint64_t to, size_t len);

static kbase_fn p_kbase = NULL;
static kread_fn p_kread = NULL;
static kwrite_fn p_kwrite = NULL;

/* PMGR physical base from device tree: arm-io offset 0x0E000000
 * On A9 S8000, the physical base of arm-io is 0x200000000
 * So PMGR physical = 0x20E000000
 * But kernel virtual addresses are what we need.
 *
 * Alternative approach: use IOKit to get the MMIO mapping directly.
 * Or, find the PMGR driver's mapped address in kernel memory.
 *
 * For now, we'll read physical memory via kread if the implementation
 * supports it, or find the kernel's gPhysBase/gVirtBase to do phys2virt.
 */

/* Known GPU PLL register offsets within GFX power domain */
/* From OrchardLinux: GPU pstate PLL is in PMGR GFX cluster */

static int load_libkrw(void) {
    void *handle;

    /* Try libkrw-dopamine first (Dopamine jailbreak specific) */
    handle = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!handle)
        handle = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!handle) {
        fprintf(stderr, "ERROR: Cannot load libkrw: %s\n", dlerror());
        return -1;
    }

    p_kbase = (kbase_fn)dlsym(handle, "kbase");
    p_kread = (kread_fn)dlsym(handle, "kread");
    p_kwrite = (kwrite_fn)dlsym(handle, "kwrite");

    if (!p_kbase || !p_kread || !p_kwrite) {
        fprintf(stderr, "ERROR: Missing libkrw symbols: kbase=%p kread=%p kwrite=%p\n",
                (void*)p_kbase, (void*)p_kread, (void*)p_kwrite);
        /* Try alternate symbol names */
        if (!p_kread) p_kread = (kread_fn)dlsym(handle, "kreadbuf");
        if (!p_kwrite) p_kwrite = (kwrite_fn)dlsym(handle, "kwritebuf");
        if (!p_kread || !p_kwrite) {
            fprintf(stderr, "ERROR: Still missing kread/kwrite\n");
            return -1;
        }
    }

    return 0;
}

static int kread64(uint64_t addr, uint64_t *val) {
    return p_kread(addr, val, sizeof(uint64_t));
}

static int kread32(uint64_t addr, uint32_t *val) {
    return p_kread(addr, val, sizeof(uint32_t));
}

static int kwrite32(uint64_t addr, uint32_t val) {
    return p_kwrite(&val, addr, sizeof(uint32_t));
}

static int kwrite64(uint64_t addr, uint64_t val) {
    return p_kwrite(&val, addr, sizeof(uint64_t));
}

/*
 * Find the gPhysBase and gVirtBase kernel globals to translate
 * physical addresses to kernel virtual addresses.
 *
 * On XNU, kvtophys(va) = va - gVirtBase + gPhysBase
 * So phystokv(pa) = pa - gPhysBase + gVirtBase
 */
static uint64_t g_kbase = 0;
static uint64_t g_physbase = 0;
static uint64_t g_virtbase = 0;

static uint64_t phys_to_kv(uint64_t phys) {
    if (g_physbase == 0 || g_virtbase == 0) return 0;
    return phys - g_physbase + g_virtbase;
}

/*
 * Search for gPhysBase/gVirtBase in kernel DATA segment.
 * These are set early in arm_vm_init and don't change.
 *
 * On A9 iOS 15, typical values:
 *   gPhysBase ~ 0x800000000  (DRAM start)
 *   gVirtBase ~ 0xFFFFFFF000000000 + something
 *
 * We can find them by scanning for known patterns or by
 * reading them from known offsets relative to kbase.
 *
 * Alternative: scan the kernel's __DATA segment for a pair of
 * adjacent uint64_t where one looks like a physical address
 * (0x8xxxxxxxx) and the other looks like a kernel virtual address
 * (0xFFFFFFFxxxxxxxxx).
 */
static int find_phys_virt_base(void) {
    int ret;
    uint64_t kbase;

    ret = p_kbase(&kbase);
    if (ret != 0) {
        fprintf(stderr, "ERROR: kbase() failed: %d\n", ret);
        return ret;
    }
    g_kbase = kbase;
    printf("kbase: 0x%016llX\n", (unsigned long long)kbase);

    /* Scan kernel DATA segment for gPhysBase/gVirtBase pair.
     * They're typically at a fixed offset. On iOS 15 A9:
     * DATA segment starts at kbase + text_size (varies by kernel).
     *
     * Strategy: scan from kbase+0x600000 to kbase+0xA00000 looking for
     * adjacent (phys_addr, virt_addr) pair where:
     *   phys_addr & 0xF00000000 == 0x800000000 (DRAM range)
     *   virt_addr & 0xFFFFFFF000000000 == 0xFFFFFFF000000000
     */
    printf("Scanning for gPhysBase/gVirtBase...\n");

    uint64_t scan_start = kbase + 0x600000;
    uint64_t scan_end = kbase + 0xC00000;
    uint8_t buf[4096];

    for (uint64_t addr = scan_start; addr < scan_end; addr += sizeof(buf)) {
        ret = p_kread(addr, buf, sizeof(buf));
        if (ret != 0) continue;

        for (size_t i = 0; i < sizeof(buf) - 16; i += 8) {
            uint64_t v1 = *(uint64_t*)(buf + i);
            uint64_t v2 = *(uint64_t*)(buf + i + 8);

            /* Check if v1 looks like gPhysBase (physical DRAM addr)
             * and v2 looks like gVirtBase (kernel virtual addr) */
            if ((v1 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v2 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                (v1 & 0xFFF) == 0 && (v2 & 0xFFF) == 0) {
                g_physbase = v1;
                g_virtbase = v2;
                printf("FOUND: gPhysBase=0x%016llX gVirtBase=0x%016llX at kbase+0x%llX\n",
                       (unsigned long long)v1, (unsigned long long)v2,
                       (unsigned long long)(addr + i - kbase));
                return 0;
            }
            /* Or reversed order */
            if ((v2 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v1 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                (v1 & 0xFFF) == 0 && (v2 & 0xFFF) == 0) {
                g_physbase = v2;
                g_virtbase = v1;
                printf("FOUND: gPhysBase=0x%016llX gVirtBase=0x%016llX at kbase+0x%llX\n",
                       (unsigned long long)v2, (unsigned long long)v1,
                       (unsigned long long)(addr + i - kbase));
                return 0;
            }
        }
    }

    fprintf(stderr, "ERROR: Could not find gPhysBase/gVirtBase\n");
    return -1;
}

/*
 * Read a physical address via kernel virtual translation
 */
static int phys_read32(uint64_t phys_addr, uint32_t *val) {
    uint64_t kv = phys_to_kv(phys_addr);
    if (kv == 0) return -1;
    return kread32(kv, val);
}

static int phys_write32(uint64_t phys_addr, uint32_t val) {
    uint64_t kv = phys_to_kv(phys_addr);
    if (kv == 0) return -1;
    return kwrite32(kv, val);
}

/*
 * PMGR GPU PState registers
 * Physical base of PMGR: 0x20E000000
 * GPU power domain clock config: PMGR + offset (need to find)
 *
 * From OrchardLinux:
 * - GPU PLL config is writable through PMGR
 * - Memory clock at PMGR+0x68000, low nibble selects state (12 or 13)
 * - GPU PLL divisors determine frequency
 *
 * S8000 PMGR GPU clock register structure (from Apple DT + RE):
 * The GFX power state is controlled by registers in the PMGR block.
 */

/* PMGR physical base for S8000 */
#define PMGR_PHYS_BASE 0x20E000000ULL

/* Memory/SoC clock register offset */
#define PMGR_MEMCLK_OFFSET 0x68000

/* GPU DVFS register offsets (from OrchardLinux) */
/* These control the GPU PLL and are in the GFX PMGR block */

static void print_info(void) {
    int ret;
    uint32_t val;

    printf("\n=== GPU Overclock Info ===\n");
    printf("Device: iPhone 6s (A9 S8000)\n");
    printf("kbase: 0x%016llX\n", (unsigned long long)g_kbase);
    printf("gPhysBase: 0x%016llX\n", (unsigned long long)g_physbase);
    printf("gVirtBase: 0x%016llX\n", (unsigned long long)g_virtbase);

    /* Read PMGR base register to verify access */
    uint64_t pmgr_kv = phys_to_kv(PMGR_PHYS_BASE);
    printf("PMGR kv: 0x%016llX\n", (unsigned long long)pmgr_kv);

    if (pmgr_kv) {
        ret = kread32(pmgr_kv, &val);
        printf("PMGR[0x0]: 0x%08X (ret=%d)\n", val, ret);

        /* Read memory clock register */
        ret = kread32(pmgr_kv + PMGR_MEMCLK_OFFSET, &val);
        printf("PMGR+0x68000 (memclk): 0x%08X (ret=%d)\n", val, ret);

        /* Scan for GPU-related registers in PMGR */
        printf("\nPMGR GPU area scan:\n");
        for (uint32_t off = 0x50000; off < 0x70000; off += 0x1000) {
            ret = kread32(pmgr_kv + off, &val);
            if (ret == 0 && val != 0)
                printf("  PMGR+0x%05X: 0x%08X\n", off, val);
        }
    }
}

static void do_memclk_boost(void) {
    int ret;
    uint32_t val;
    uint64_t pmgr_kv = phys_to_kv(PMGR_PHYS_BASE);
    uint64_t memclk_addr = pmgr_kv + PMGR_MEMCLK_OFFSET;

    printf("\n=== Memory Clock Boost ===\n");

    ret = kread32(memclk_addr, &val);
    printf("Current memclk reg: 0x%08X (ret=%d)\n", val, ret);
    if (ret != 0) {
        fprintf(stderr, "ERROR: Cannot read memclk register\n");
        return;
    }

    uint32_t cur_state = val & 0xF;
    printf("Current state: %u\n", cur_state);

    if (cur_state == 13) {
        printf("Already at state 13 (boosted)\n");
        return;
    }

    /* OrchardLinux: only states 12 and 13 are accepted. State 13 boosts
     * CPU memset throughput from 4.6 to 7.0 GB/s */
    uint32_t new_val = (val & ~0xF) | 13;
    printf("Setting state 13: 0x%08X -> 0x%08X\n", val, new_val);

    ret = kwrite32(memclk_addr, new_val);
    if (ret != 0) {
        fprintf(stderr, "ERROR: kwrite32 failed: %d\n", ret);
        return;
    }

    /* Poll bit 31 for completion */
    for (int i = 0; i < 100; i++) {
        ret = kread32(memclk_addr, &val);
        if (ret != 0) break;
        if (val & (1u << 31)) {
            printf("Memory clock boost COMPLETE: 0x%08X\n", val);
            return;
        }
        usleep(1000);
    }
    printf("Warning: bit 31 not set after polling. val=0x%08X\n", val);
}

static void usage(const char *prog) {
    printf("Usage: %s [--info | --memclk | --all]\n", prog);
    printf("  --info     Show current GPU/memory clock info\n");
    printf("  --memclk   Boost memory clock (state 12->13)\n");
    printf("  --all      Apply all overclock settings\n");
    printf("\nWARNING: This tool modifies hardware registers.\n");
    printf("Incorrect values can cause SoC hang or reboot.\n");
}

int main(int argc, char **argv) {
    int ret;

    if (argc < 2) {
        usage(argv[0]);
        return 1;
    }

    if (getuid() != 0) {
        fprintf(stderr, "ERROR: Must run as root\n");
        return 1;
    }

    printf("overclock v0.1 - iPhone 6s GPU Overclock\n");

    ret = load_libkrw();
    if (ret != 0) return 1;
    printf("libkrw loaded OK\n");

    ret = find_phys_virt_base();
    if (ret != 0) return 1;

    if (strcmp(argv[1], "--info") == 0) {
        print_info();
    } else if (strcmp(argv[1], "--memclk") == 0) {
        do_memclk_boost();
    } else if (strcmp(argv[1], "--all") == 0) {
        print_info();
        do_memclk_boost();
    } else {
        usage(argv[0]);
        return 1;
    }

    return 0;
}
