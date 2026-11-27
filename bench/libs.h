// The libraries the bench compares texzel against, behind one C header so Zig can import it.
//
// bcdec, etcdec and stb_dxt are used directly. The C++ libraries and bc7enc's inline setup get small
// C wrappers, implemented in libs.c, libs_rgbcx.cpp and libs_etcpak.cpp.

#ifndef TEXZEL_BENCH_LIBS_H
#define TEXZEL_BENCH_LIBS_H

#include <stddef.h>
#include <stdint.h>

#include "bcdec.h"
#include "etcdec.h"
#include "stb_dxt.h"

#ifdef __cplusplus
extern "C" {
#endif

// bc7enc (richgel999/bc7enc). `rgba` is 16 texels in row order.
void bc7enc_bench_init(void);
void bc7enc_bench_encode(void* dst, const uint8_t* rgba, uint32_t uber_level);

// rgbcx and bc7decomp from the same repo. Blocks are 16 texels in row order: RGBA for BC1, BC3 and BC7,
// one byte per texel for BC4 and two for BC5.
void rgbcx_bench_init(void);
void rgbcx_bench_encode_bc1(uint32_t level, void* dst, const uint8_t* rgba);
void rgbcx_bench_encode_bc3(uint32_t level, void* dst, const uint8_t* rgba);
void rgbcx_bench_encode_bc4(void* dst, const uint8_t* r);
void rgbcx_bench_encode_bc5(void* dst, const uint8_t* rg);
void rgbcx_bench_unpack_bc1(const void* src, uint8_t* rgba);
void rgbcx_bench_unpack_bc3(const void* src, uint8_t* rgba);
void rgbcx_bench_unpack_bc4(const void* src, uint8_t* r);
void rgbcx_bench_unpack_bc5(const void* src, uint8_t* rg);
void bc7decomp_bench_unpack(const void* src, uint8_t* rgba);

// etcpak, whole images of 32 bit texels whose width and height are multiples of 4.
enum etcpak_bench_format {
    ETCPAK_BENCH_ETC1,
    ETCPAK_BENCH_ETC2_RGB,
    ETCPAK_BENCH_ETC2_RGB_NO_HEURISTICS,
    ETCPAK_BENCH_ETC2_RGBA,
    ETCPAK_BENCH_ETC2_RGBA_NO_HEURISTICS,
    ETCPAK_BENCH_EAC_R,
    ETCPAK_BENCH_EAC_RG,
    ETCPAK_BENCH_BC1,
    ETCPAK_BENCH_BC3,
    ETCPAK_BENCH_BC4,
    ETCPAK_BENCH_BC5,
    ETCPAK_BENCH_BC7,
};
void etcpak_bench_compress(int format, const uint32_t* src, uint64_t* dst, uint32_t width, uint32_t height);
// Takes the encode formats too. The ETC variants all decode the same way.
void etcpak_bench_decompress(int format, const uint64_t* src, uint32_t* dst, uint32_t width, uint32_t height);

// astcenc, decode only. Writes tightly packed rows, RGBA8 the way its decode_unorm8 mode does for
// the LDR profiles and RGBA16F for HDR. Returns 0 if astcenc refused.
enum astcenc_bench_profile {
    ASTCENC_BENCH_LDR,
    ASTCENC_BENCH_LDR_SRGB,
    ASTCENC_BENCH_HDR,
};
int astcenc_bench_decompress(const uint8_t* data, size_t data_len, uint8_t* rgba, uint32_t width, uint32_t height,
                             uint32_t block_width, uint32_t block_height, int profile);

#ifdef __cplusplus
}
#endif

#endif
