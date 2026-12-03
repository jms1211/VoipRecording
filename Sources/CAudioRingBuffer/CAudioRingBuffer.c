#include "CAudioRingBuffer.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct CARingBuffer {
    float *buffer;
    size_t slot_count; // capacity + 1 so full vs empty is unambiguous
    size_t capacity;
    _Atomic size_t write_index;
    _Atomic size_t read_index;
};

CARingBuffer *CARingBufferCreate(size_t capacity) {
    if (capacity == 0 || capacity > SIZE_MAX - 1) {
        return NULL;
    }
    CARingBuffer *rb = (CARingBuffer *)calloc(1, sizeof(CARingBuffer));
    if (!rb) {
        return NULL;
    }
    size_t slots = capacity + 1;
    rb->buffer = (float *)calloc(slots, sizeof(float));
    if (!rb->buffer) {
        free(rb);
        return NULL;
    }
    rb->slot_count = slots;
    rb->capacity = capacity;
    atomic_init(&rb->write_index, 0);
    atomic_init(&rb->read_index, 0);
    return rb;
}

void CARingBufferDestroy(CARingBuffer *rb) {
    if (!rb) {
        return;
    }
    free(rb->buffer);
    free(rb);
}

size_t CARingBufferCapacity(const CARingBuffer *rb) {
    return rb ? rb->capacity : 0;
}

size_t CARingBufferAvailableToRead(const CARingBuffer *rb) {
    if (!rb) {
        return 0;
    }
    size_t w = atomic_load_explicit(&rb->write_index, memory_order_acquire);
    size_t r = atomic_load_explicit(&rb->read_index, memory_order_relaxed);
    if (w >= r) {
        return w - r;
    }
    return rb->slot_count - r + w;
}

size_t CARingBufferAvailableToWrite(const CARingBuffer *rb) {
    if (!rb) {
        return 0;
    }
    size_t w = atomic_load_explicit(&rb->write_index, memory_order_relaxed);
    size_t r = atomic_load_explicit(&rb->read_index, memory_order_acquire);
    size_t used = (w >= r) ? (w - r) : (rb->slot_count - r + w);
    return rb->capacity - used;
}

size_t CARingBufferWrite(CARingBuffer *rb, const float *src, size_t count) {
    if (!rb || !src || count == 0) {
        return 0;
    }
    size_t w = atomic_load_explicit(&rb->write_index, memory_order_relaxed);
    size_t r = atomic_load_explicit(&rb->read_index, memory_order_acquire);
    size_t used = (w >= r) ? (w - r) : (rb->slot_count - r + w);
    size_t avail = rb->capacity - used;
    size_t to_write = count < avail ? count : avail;
    if (to_write == 0) {
        return 0;
    }

    size_t first_chunk = rb->slot_count - w;
    if (first_chunk > to_write) {
        first_chunk = to_write;
    }
    memcpy(&rb->buffer[w], src, first_chunk * sizeof(float));

    size_t remaining = to_write - first_chunk;
    if (remaining > 0) {
        memcpy(&rb->buffer[0], src + first_chunk, remaining * sizeof(float));
    }

    size_t next_w = (w + to_write) % rb->slot_count;
    atomic_store_explicit(&rb->write_index, next_w, memory_order_release);
    return to_write;
}

size_t CARingBufferRead(CARingBuffer *rb, float *dst, size_t count) {
    if (!rb || !dst || count == 0) {
        return 0;
    }
    size_t w = atomic_load_explicit(&rb->write_index, memory_order_acquire);
    size_t r = atomic_load_explicit(&rb->read_index, memory_order_relaxed);
    size_t avail = (w >= r) ? (w - r) : (rb->slot_count - r + w);
    size_t to_read = count < avail ? count : avail;
    if (to_read == 0) {
        return 0;
    }

    size_t first_chunk = rb->slot_count - r;
    if (first_chunk > to_read) {
        first_chunk = to_read;
    }
    memcpy(dst, &rb->buffer[r], first_chunk * sizeof(float));

    size_t remaining = to_read - first_chunk;
    if (remaining > 0) {
        memcpy(dst + first_chunk, &rb->buffer[0], remaining * sizeof(float));
    }

    size_t next_r = (r + to_read) % rb->slot_count;
    atomic_store_explicit(&rb->read_index, next_r, memory_order_release);
    return to_read;
}

size_t CARingBufferDropOldest(CARingBuffer *rb, size_t count) {
    if (!rb || count == 0) {
        return 0;
    }
    size_t w = atomic_load_explicit(&rb->write_index, memory_order_acquire);
    size_t r = atomic_load_explicit(&rb->read_index, memory_order_relaxed);
    size_t avail = (w >= r) ? (w - r) : (rb->slot_count - r + w);
    size_t to_drop = count < avail ? count : avail;
    if (to_drop == 0) {
        return 0;
    }

    size_t next_r = (r + to_drop) % rb->slot_count;
    atomic_store_explicit(&rb->read_index, next_r, memory_order_release);
    return to_drop;
}

void CARingBufferReset(CARingBuffer *rb) {
    if (!rb) {
        return;
    }
    atomic_store_explicit(&rb->write_index, 0, memory_order_release);
    atomic_store_explicit(&rb->read_index, 0, memory_order_release);
}
