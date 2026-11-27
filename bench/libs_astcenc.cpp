// astcenc wrapped for C. See libs.h.

#include "astcenc.h"

#include "libs.h"

namespace {

// Setting a context up builds a lot of tables, so keep one per footprint and profile
astcenc_context* contexts[13][13][3] = {};

astcenc_context* context_for(uint32_t block_width, uint32_t block_height, int profile_index) {
    astcenc_context*& context = contexts[block_width][block_height][profile_index];
    if (context) return context;

    astcenc_config config;
    const astcenc_profile profiles[3] = {ASTCENC_PRF_LDR, ASTCENC_PRF_LDR_SRGB, ASTCENC_PRF_HDR};
    const astcenc_profile profile = profiles[profile_index];
    // 8 bit output rounds the spec's decode_unorm8 way, half floats don't need it
    const unsigned int flags = ASTCENC_FLG_DECOMPRESS_ONLY | (profile_index == ASTCENC_BENCH_HDR ? 0 : ASTCENC_FLG_USE_DECODE_UNORM8);
    if (astcenc_config_init(profile, block_width, block_height, 1, ASTCENC_PRE_MEDIUM, flags, &config) != ASTCENC_SUCCESS) return nullptr;
    if (astcenc_context_alloc(&config, 1, &context, nullptr) != ASTCENC_SUCCESS) return nullptr;
    return context;
}

}

extern "C" {

int astcenc_bench_decompress(const uint8_t* data, size_t data_len, uint8_t* rgba, uint32_t width, uint32_t height,
                             uint32_t block_width, uint32_t block_height, int profile) {
    astcenc_context* context = context_for(block_width, block_height, profile);
    if (!context) return 0;

    void* slices[1] = {rgba};
    // Value initialized so any fields newer astcenc versions add start at zero, like row_stride
    astcenc_image image{};
    image.dim_x = width;
    image.dim_y = height;
    image.dim_z = 1;
    image.data_type = profile == ASTCENC_BENCH_HDR ? ASTCENC_TYPE_F16 : ASTCENC_TYPE_U8;
    image.data = slices;

    const astcenc_swizzle swizzle = {ASTCENC_SWZ_R, ASTCENC_SWZ_G, ASTCENC_SWZ_B, ASTCENC_SWZ_A};
    return astcenc_decompress_image(context, data, data_len, &image, &swizzle, 0) == ASTCENC_SUCCESS;
}

}
