// rgbcx and bc7decomp wrapped for C. See libs.h.

// rgbcx uses these without including them
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define RGBCX_IMPLEMENTATION
#include "rgbcx.h"
#include "bc7decomp.h"

extern "C" {

void rgbcx_bench_init(void) { rgbcx::init(); }

void rgbcx_bench_encode_bc1(uint32_t level, void* dst, const uint8_t* rgba) {
    rgbcx::encode_bc1(level, dst, rgba, true, false);
}

void rgbcx_bench_encode_bc3(uint32_t level, void* dst, const uint8_t* rgba) {
    rgbcx::encode_bc3(level, dst, rgba);
}

void rgbcx_bench_encode_bc4(void* dst, const uint8_t* r) { rgbcx::encode_bc4(dst, r, 1); }

void rgbcx_bench_encode_bc5(void* dst, const uint8_t* rg) { rgbcx::encode_bc5(dst, rg, 0, 1, 2); }

void rgbcx_bench_unpack_bc1(const void* src, uint8_t* rgba) { rgbcx::unpack_bc1(src, rgba); }

void rgbcx_bench_unpack_bc3(const void* src, uint8_t* rgba) { rgbcx::unpack_bc3(src, rgba); }

void rgbcx_bench_unpack_bc4(const void* src, uint8_t* r) { rgbcx::unpack_bc4(src, r, 1); }

void rgbcx_bench_unpack_bc5(const void* src, uint8_t* rg) { rgbcx::unpack_bc5(src, rg, 0, 1, 2); }

void bc7decomp_bench_unpack(const void* src, uint8_t* rgba) {
    bc7decomp::unpack_bc7(src, reinterpret_cast<bc7decomp::color_rgba*>(rgba));
}

}
