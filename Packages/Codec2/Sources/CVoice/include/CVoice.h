#pragma once
#include <stdint.h>
#include <stddef.h>

// Decode one independently encoded SAR packet. Returns samples written or zero.
size_t sm_decode_voice(uint8_t mode, const uint8_t *input, size_t bytes,
                       int16_t *output, size_t capacity);

// Encode a single packet of whole 8 kHz mono frames. Returns bytes written or zero.
size_t sm_encode_voice(uint8_t mode, const int16_t *input, size_t samples,
                       uint8_t *output, size_t capacity);
