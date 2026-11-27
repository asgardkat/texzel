// bc7enc's setup wrapped up. See libs.h.

#include "libs.h"

#include "bc7enc.h"

// bc7enc's setup functions are C99 inline definitions, these make this file provide the real ones for
// builds that don't inline them
extern void bc7enc_compress_block_params_init(bc7enc_compress_block_params* p);
extern void bc7enc_compress_block_params_init_linear_weights(bc7enc_compress_block_params* p);
extern void bc7enc_compress_block_params_init_perceptual_weights(bc7enc_compress_block_params* p);

static bc7enc_compress_block_params bc7enc_params[BC7ENC_MAX_UBER_LEVEL + 1];

void bc7enc_bench_init(void) {
    bc7enc_compress_block_init();
    for (uint32_t level = 0; level <= BC7ENC_MAX_UBER_LEVEL; level++) {
        bc7enc_compress_block_params_init(&bc7enc_params[level]);
        bc7enc_params[level].m_uber_level = level;
    }
}

void bc7enc_bench_encode(void* dst, const uint8_t* rgba, uint32_t uber_level) {
    bc7enc_compress_block(dst, rgba, &bc7enc_params[uber_level]);
}
