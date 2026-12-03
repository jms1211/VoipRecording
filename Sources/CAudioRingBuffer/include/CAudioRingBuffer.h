#ifndef CAUDIO_RING_BUFFER_H
#define CAUDIO_RING_BUFFER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Lock-free / wait-free single-producer single-consumer (SPSC) ring buffer for float PCM samples.
/// Safe for real-time Core Audio IOProc callbacks (zero heap allocations during read/write).
typedef struct CARingBuffer CARingBuffer;

/// Creates a ring buffer that can hold `capacity` float samples.
/// Returns NULL if capacity == 0 or allocation fails.
CARingBuffer * _Nullable CARingBufferCreate(size_t capacity);

/// Frees all resources associated with the ring buffer.
void CARingBufferDestroy(CARingBuffer * _Nullable rb);

/// Returns the total usable capacity in float samples.
size_t CARingBufferCapacity(const CARingBuffer * _Nonnull rb);

/// Returns the number of float samples currently available to read (consumer thread).
size_t CARingBufferAvailableToRead(const CARingBuffer * _Nonnull rb);

/// Returns the number of float samples currently available to write (producer thread).
size_t CARingBufferAvailableToWrite(const CARingBuffer * _Nonnull rb);

/// Writes up to `count` float samples into the ring buffer (producer thread).
/// Returns the actual number of samples written.
size_t CARingBufferWrite(CARingBuffer * _Nonnull rb, const float * _Nonnull src, size_t count);

/// Reads up to `count` float samples from the ring buffer (consumer thread).
/// Returns the actual number of samples read.
size_t CARingBufferRead(CARingBuffer * _Nonnull rb, float * _Nonnull dst, size_t count);

/// Advances the read index to discard up to `count` oldest samples (consumer thread).
/// Returns the actual number of samples discarded.
size_t CARingBufferDropOldest(CARingBuffer * _Nonnull rb, size_t count);

/// Resets read and write indices to zero. Only call when neither producer nor consumer is active.
void CARingBufferReset(CARingBuffer * _Nonnull rb);

#ifdef __cplusplus
}
#endif

#endif /* CAUDIO_RING_BUFFER_H */
