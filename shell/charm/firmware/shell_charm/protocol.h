// Wire format between the charm and the Mac bridge. Pure C++, no Arduino
// headers, so the bridge's tests compile it on any machine and check it
// against shell_charm/protocol.py.
//
//   A5 5A | type | length (uint16 LE) | payload | check (XOR of type, length, payload)
//
// Types: 'M' message (UTF-8 fields joined by 0x1F), 'A' audio (16 kHz s16le stereo).
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace charm {

constexpr uint8_t kMagic0 = 0xA5;
constexpr uint8_t kMagic1 = 0x5A;
constexpr uint8_t kMessage = 'M';
constexpr uint8_t kAudio = 'A';
constexpr uint8_t kPicture = 'P';  // Mac to charm: 4-byte offset + RGB565 pixels
constexpr size_t kMaxPayload = 4096;
constexpr size_t kMaxFrame = kMaxPayload + 6;
constexpr char kSep = 0x1F;

inline uint8_t check(uint8_t type, const uint8_t* p, size_t n) {
  uint8_t c = type ^ (uint8_t)(n & 0xFF) ^ (uint8_t)(n >> 8);
  for (size_t i = 0; i < n; i++) c ^= p[i];
  return c;
}

// Writes one frame into out (at least n + 6 bytes). Returns its size, or 0.
inline size_t encode(uint8_t type, const uint8_t* payload, size_t n, uint8_t* out) {
  if (n > kMaxPayload) return 0;
  out[0] = kMagic0;
  out[1] = kMagic1;
  out[2] = type;
  out[3] = (uint8_t)(n & 0xFF);
  out[4] = (uint8_t)(n >> 8);
  if (n) memcpy(out + 5, payload, n);
  out[5 + n] = check(type, payload, n);
  return n + 6;
}

struct Frame {
  uint8_t type = 0;
  size_t length = 0;
  uint8_t payload[kMaxPayload + 1];  // +1 keeps a terminating zero for text
};

// Byte-at-a-time parser. feed() returns true when frame() holds a new, valid
// frame. Garbage, impossible lengths and bad checks are skipped.
class Parser {
 public:
  bool feed(uint8_t b) {
    switch (state_) {
      case kWaitMagic0:
        if (b == kMagic0) state_ = kWaitMagic1;
        return false;
      case kWaitMagic1:
        state_ = b == kMagic1 ? kType : (b == kMagic0 ? kWaitMagic1 : kWaitMagic0);
        return false;
      case kType:
        if (b != kMessage && b != kAudio && b != kPicture) return restart(b);
        frame_.type = b;
        state_ = kLen0;
        return false;
      case kLen0:
        len_ = b;
        state_ = kLen1;
        return false;
      case kLen1:
        len_ |= (size_t)b << 8;
        if (len_ > kMaxPayload) return restart(b);
        got_ = 0;
        state_ = len_ ? kPayload : kCheck;
        return false;
      case kPayload:
        frame_.payload[got_++] = b;
        if (got_ == len_) state_ = kCheck;
        return false;
      case kCheck:
        state_ = kWaitMagic0;
        if (b != check(frame_.type, frame_.payload, len_)) return false;
        frame_.length = len_;
        frame_.payload[len_] = 0;
        return true;
    }
    return false;
  }

  const Frame& frame() const { return frame_; }

 private:
  enum State { kWaitMagic0, kWaitMagic1, kType, kLen0, kLen1, kPayload, kCheck };
  bool restart(uint8_t b) {
    state_ = b == kMagic0 ? kWaitMagic1 : kWaitMagic0;
    return false;
  }
  State state_ = kWaitMagic0;
  size_t len_ = 0;
  size_t got_ = 0;
  Frame frame_;
};

// Splits a message payload into fields in place. Returns the field count.
inline int split(uint8_t* payload, size_t n, char** fields, int max_fields) {
  int count = 0;
  if (max_fields <= 0) return 0;
  fields[count++] = (char*)payload;
  for (size_t i = 0; i < n && count < max_fields; i++) {
    if (payload[i] == (uint8_t)kSep) {
      payload[i] = 0;
      fields[count++] = (char*)payload + i + 1;
    }
  }
  return count;
}

}  // namespace charm
