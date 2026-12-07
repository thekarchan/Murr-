#import <CoreAudio/CoreAudio.h>
#include <stdint.h>
#include <stdbool.h>

enum { MRRingFrameCapacity = 8192 };

typedef struct MRRing MRRing;
MRRing * _Nullable MRRingCreate(void);
void MRRingDestroy(MRRing * _Nonnull ring);
void MRRingWrite(MRRing * _Nonnull ring, const AudioBufferList * _Nonnull input, uint64_t time);
uint32_t MRRingRead(MRRing * _Nonnull ring, float * _Nonnull samples, uint32_t capacity, uint64_t * _Nonnull time);
bool MRRingTakeOverflow(MRRing * _Nonnull ring);
