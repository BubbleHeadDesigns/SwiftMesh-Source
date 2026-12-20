#include "CVoice.h"
#include "codec2.h"
#include <pthread.h>

// The reference synthesizer shares a random state across decoder instances.
static const int modes[] = {
    CODEC2_MODE_700C, CODEC2_MODE_1200, CODEC2_MODE_2400, CODEC2_MODE_1300,
    CODEC2_MODE_1400, CODEC2_MODE_1600, CODEC2_MODE_3200
};
static pthread_mutex_t synthesis = PTHREAD_MUTEX_INITIALIZER;

size_t sm_decode_voice(uint8_t mode, const uint8_t *input, size_t bytes,
                       int16_t *output, size_t capacity) {
    if (mode >= sizeof(modes)/sizeof(modes[0]) || !input || !output || !bytes || bytes > 160)
        return 0;
    size_t written = 0;
    pthread_mutex_lock(&synthesis);
    struct CODEC2 *decoder = codec2_create(modes[mode]);
    if (decoder) {
        const int stride = codec2_bytes_per_frame(decoder);
        const int samples = codec2_samples_per_frame(decoder);
        if (stride > 0 && samples > 0 && bytes % stride == 0 && bytes / stride <= capacity / samples) {
            for (size_t i = 0; i < bytes; i += stride) {
                codec2_decode(decoder, output + written, input + i);
                written += samples;
            }
        }
        codec2_destroy(decoder);
    }
    pthread_mutex_unlock(&synthesis);
    return written;
}

#include <string.h>

size_t sm_encode_voice(uint8_t mode, const int16_t *input, size_t samples,
                       uint8_t *output, size_t capacity) {
    if (mode >= sizeof(modes)/sizeof(modes[0]) || !input || !output || !samples || samples > 12800)
        return 0;
    size_t written = 0;
    pthread_mutex_lock(&synthesis);
    struct CODEC2 *encoder = codec2_create(modes[mode]);
    if (encoder) {
        const int stride = codec2_bytes_per_frame(encoder);
        const int block = codec2_samples_per_frame(encoder);
        int16_t frame[320];
        if (stride > 0 && block > 0 && block <= 320 && samples % block == 0 &&
            samples / block <= capacity / stride && samples / block <= 160 / stride) {
            for (size_t i = 0; i < samples; i += block) {
                memcpy(frame, input + i, block * sizeof(int16_t));
                codec2_encode(encoder, output + written, frame);
                written += stride;
            }
        }
        codec2_destroy(encoder);
    }
    pthread_mutex_unlock(&synthesis);
    return written;
}
