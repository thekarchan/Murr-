#include "AudioRing.h"
#include <stdalign.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { SlotCount = 32, SlotMask = SlotCount - 1 };
_Static_assert((SlotCount & SlotMask) == 0, "SlotCount must be a power of two");

typedef struct {
    uint64_t time;
    uint32_t frames;
    float samples[MRRingFrameCapacity];
} MRSlot;

struct MRRing {
    alignas(64) _Atomic unsigned head;
    alignas(64) _Atomic unsigned tail;
    alignas(64) _Atomic bool overflow;
    alignas(64) MRSlot slots[SlotCount];
};

MRRing *MRRingCreate(void) {
    MRRing *ring = calloc(1, sizeof(MRRing));
    if (ring) {
        atomic_init(&ring->head, 0);
        atomic_init(&ring->tail, 0);
        atomic_init(&ring->overflow, false);
    }
    return ring;
}

void MRRingDestroy(MRRing *ring) { free(ring); }

void MRRingWrite(MRRing *ring, const AudioBufferList *input, uint64_t time) {
    if (!input->mNumberBuffers) return;
    const AudioBuffer *first = &input->mBuffers[0];
    const unsigned channels = first->mNumberChannels;
    if (!channels || !first->mData || !first->mDataByteSize) return;
    const unsigned frames = first->mDataByteSize / sizeof(float) / channels;
    if (!frames) return;
    const unsigned head = atomic_load_explicit(&ring->head, memory_order_relaxed);
    const unsigned next = (head + 1) & SlotMask;

    if (frames > MRRingFrameCapacity || next == atomic_load_explicit(&ring->tail, memory_order_acquire)) {
        atomic_store_explicit(&ring->overflow, true, memory_order_relaxed);
        return;
    }

    MRSlot *slot = &ring->slots[head];
    const float *data = first->mData;
    if (input->mNumberBuffers == 1 && channels == 1) {
        memcpy(slot->samples, data, frames * sizeof(float));
    } else if (input->mNumberBuffers == 1 && channels == 2) {
        for (unsigned frame = 0; frame < frames; frame++) {
            slot->samples[frame] = 0.5f * (data[frame * 2] + data[frame * 2 + 1]);
        }
    } else {
        memset(slot->samples, 0, frames * sizeof(float));
        unsigned totalChannels = 0;
        for (unsigned buffer = 0; buffer < input->mNumberBuffers; buffer++) {
            const AudioBuffer *channelBuffer = &input->mBuffers[buffer];
            const unsigned count = channelBuffer->mNumberChannels;
            data = channelBuffer->mData;
            if (!data || !count || channelBuffer->mDataByteSize / sizeof(float) / count < frames) continue;
            for (unsigned frame = 0; frame < frames; frame++) {
                for (unsigned channel = 0; channel < count; channel++) {
                    slot->samples[frame] += data[frame * count + channel];
                }
            }
            totalChannels += count;
        }
        if (!totalChannels) return;
        const float gain = 1.0f / totalChannels;
        for (unsigned frame = 0; frame < frames; frame++) slot->samples[frame] *= gain;
    }

    slot->time = time;
    slot->frames = frames;
    atomic_store_explicit(&ring->head, next, memory_order_release);
}

uint32_t MRRingRead(MRRing *ring, float *samples, uint32_t capacity, uint64_t *time) {
    const unsigned tail = atomic_load_explicit(&ring->tail, memory_order_relaxed);
    if (tail == atomic_load_explicit(&ring->head, memory_order_acquire)) return 0;
    const MRSlot *slot = &ring->slots[tail];
    *time = slot->time;
    const uint32_t frames = slot->frames <= capacity ? slot->frames : capacity;
    memcpy(samples, slot->samples, frames * sizeof(float));
    atomic_store_explicit(&ring->tail, (tail + 1) & SlotMask, memory_order_release);
    return frames;
}

bool MRRingTakeOverflow(MRRing *ring) {
    return atomic_exchange_explicit(&ring->overflow, false, memory_order_relaxed);
}
