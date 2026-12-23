#pragma once

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <cstring>
#include <vector>

namespace caepo {

// Single-producer, single-consumer lock-free stereo ring buffer.
// Capacity is rounded up to a power of two. Zero allocations after construction.
class StereoRingBuffer {
public:
    explicit StereoRingBuffer(size_t minCapacity = 16384) {
        size_t cap = 1;
        while (cap < minCapacity) {
            cap <<= 1;
        }
        m_capacity = cap;
        m_mask = cap - 1;
        m_left.assign(cap, 0.0f);
        m_right.assign(cap, 0.0f);
        m_readIndex.store(0, std::memory_order_relaxed);
        m_writeIndex.store(0, std::memory_order_relaxed);
    }

    size_t capacity() const { return m_capacity; }

    size_t availableToRead() const {
        const size_t w = m_writeIndex.load(std::memory_order_acquire);
        const size_t r = m_readIndex.load(std::memory_order_relaxed);
        return w - r;
    }

    size_t availableToWrite() const {
        const size_t w = m_writeIndex.load(std::memory_order_relaxed);
        const size_t r = m_readIndex.load(std::memory_order_acquire);
        return m_capacity - (w - r);
    }

    void reset() {
        m_readIndex.store(0, std::memory_order_relaxed);
        m_writeIndex.store(0, std::memory_order_relaxed);
        std::fill(m_left.begin(), m_left.end(), 0.0f);
        std::fill(m_right.begin(), m_right.end(), 0.0f);
    }

    size_t write(const float* left, const float* right, size_t count) {
        const size_t w = m_writeIndex.load(std::memory_order_relaxed);
        const size_t r = m_readIndex.load(std::memory_order_acquire);
        const size_t freeSpace = m_capacity - (w - r);
        const size_t toWrite = std::min(count, freeSpace);
        if (toWrite == 0) return 0;

        const size_t start = w & m_mask;
        const size_t first = std::min(toWrite, m_capacity - start);
        const size_t second = toWrite - first;

        std::memcpy(m_left.data() + start, left, first * sizeof(float));
        std::memcpy(m_right.data() + start, right, first * sizeof(float));
        if (second > 0) {
            std::memcpy(m_left.data(), left + first, second * sizeof(float));
            std::memcpy(m_right.data(), right + first, second * sizeof(float));
        }

        m_writeIndex.store(w + toWrite, std::memory_order_release);
        return toWrite;
    }

    size_t writeSilence(size_t count) {
        const size_t w = m_writeIndex.load(std::memory_order_relaxed);
        const size_t r = m_readIndex.load(std::memory_order_acquire);
        const size_t freeSpace = m_capacity - (w - r);
        const size_t toWrite = std::min(count, freeSpace);
        if (toWrite == 0) return 0;

        const size_t start = w & m_mask;
        const size_t first = std::min(toWrite, m_capacity - start);
        const size_t second = toWrite - first;

        std::memset(m_left.data() + start, 0, first * sizeof(float));
        std::memset(m_right.data() + start, 0, first * sizeof(float));
        if (second > 0) {
            std::memset(m_left.data(), 0, second * sizeof(float));
            std::memset(m_right.data(), 0, second * sizeof(float));
        }

        m_writeIndex.store(w + toWrite, std::memory_order_release);
        return toWrite;
    }

    size_t read(float* left, float* right, size_t count) {
        const size_t r = m_readIndex.load(std::memory_order_relaxed);
        const size_t w = m_writeIndex.load(std::memory_order_acquire);
        const size_t avail = w - r;
        const size_t toRead = std::min(count, avail);
        if (toRead == 0) return 0;

        const size_t start = r & m_mask;
        const size_t first = std::min(toRead, m_capacity - start);
        const size_t second = toRead - first;

        std::memcpy(left, m_left.data() + start, first * sizeof(float));
        std::memcpy(right, m_right.data() + start, first * sizeof(float));
        if (second > 0) {
            std::memcpy(left + first, m_left.data(), second * sizeof(float));
            std::memcpy(right + first, m_right.data(), second * sizeof(float));
        }

        m_readIndex.store(r + toRead, std::memory_order_release);
        return toRead;
    }

    void discard(size_t count) {
        const size_t r = m_readIndex.load(std::memory_order_relaxed);
        const size_t w = m_writeIndex.load(std::memory_order_acquire);
        const size_t toDrop = std::min(count, w - r);
        m_readIndex.store(r + toDrop, std::memory_order_release);
    }

private:
    size_t m_capacity = 0;
    size_t m_mask = 0;
    std::vector<float> m_left;
    std::vector<float> m_right;
    alignas(64) std::atomic<size_t> m_readIndex{0};
    alignas(64) std::atomic<size_t> m_writeIndex{0};
};

} // namespace caepo
