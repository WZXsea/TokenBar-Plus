#ifndef C_WORK_BUDDY_SAND_H
#define C_WORK_BUDDY_SAND_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { WBSandCapacity = 5390 };
typedef struct WBSandWorld WBSandWorld;

// Artwork coordinates (104 x 128, y increases downwards). ID survives every quota update.
typedef struct WBSandGrain {
    float x, y, radius;
    int32_t id;
    bool isLower;
} WBSandGrain;

// Both entry points use the same initial packing. A null output queries the total count.
int32_t WBSandStaticGrains(int32_t upperCount, int32_t lowerCount, WBSandGrain *out, int32_t capacity);
WBSandWorld *WBSandCreate(int32_t upperCount, int32_t lowerCount);
void WBSandDestroy(WBSandWorld *world);
void WBSandTap(WBSandWorld *world);
void WBSandSetTargetLower(WBSandWorld *world, int32_t lowerCount);
// Advance by seconds at a fixed 120 Hz. Returns true while further frames are needed.
bool WBSandStep(WBSandWorld *world, float seconds);
// Settle immediately at the target after a hidden/interrupted animation.
void WBSandFinish(WBSandWorld *world);
int32_t WBSandCopyGrains(const WBSandWorld *world, WBSandGrain *out, int32_t capacity);

#ifdef __cplusplus
}
#endif
#endif
