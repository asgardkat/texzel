// etcpak wrapped for C. See libs.h.

// Only etcpak's headers are on this file's include path, so this is etcpak's bc7enc.h
#include "Decode.hpp"
#include "ProcessDxtc.hpp"
#include "ProcessRGB.hpp"
#include "bc7enc.h"

#include "libs.h"

extern "C" {

void etcpak_bench_compress(int format, const uint32_t* src, uint64_t* dst, uint32_t width, uint32_t height) {
    const uint32_t blocks = width * height / 16;
    switch (format) {
        case ETCPAK_BENCH_ETC1: CompressEtc1Rgb(src, dst, blocks, width); break;
        case ETCPAK_BENCH_ETC2_RGB: CompressEtc2Rgb(src, dst, blocks, width, true); break;
        case ETCPAK_BENCH_ETC2_RGB_NO_HEURISTICS: CompressEtc2Rgb(src, dst, blocks, width, false); break;
        case ETCPAK_BENCH_ETC2_RGBA: CompressEtc2Rgba(src, dst, blocks, width, true); break;
        case ETCPAK_BENCH_ETC2_RGBA_NO_HEURISTICS: CompressEtc2Rgba(src, dst, blocks, width, false); break;
        case ETCPAK_BENCH_EAC_R: CompressEacR(src, dst, blocks, width); break;
        case ETCPAK_BENCH_EAC_RG: CompressEacRg(src, dst, blocks, width); break;
        case ETCPAK_BENCH_BC1: CompressBc1(src, dst, blocks, width); break;
        case ETCPAK_BENCH_BC3: CompressBc3(src, dst, blocks, width); break;
        case ETCPAK_BENCH_BC4: CompressBc4(src, dst, blocks, width); break;
        case ETCPAK_BENCH_BC5: CompressBc5(src, dst, blocks, width); break;
        case ETCPAK_BENCH_BC7: {
            static bc7enc_compress_block_params params = [] {
                bc7enc_compress_block_params p;
                bc7enc_compress_block_params_init(&p);
                bc7enc_compress_block_init();
                return p;
            }();
            CompressBc7(src, dst, blocks, width, &params);
            break;
        }
    }
}

void etcpak_bench_decompress(int format, const uint64_t* src, uint32_t* dst, uint32_t width, uint32_t height) {
    const int32_t w = static_cast<int32_t>(width);
    const int32_t h = static_cast<int32_t>(height);
    switch (format) {
        case ETCPAK_BENCH_ETC1:
        case ETCPAK_BENCH_ETC2_RGB:
        case ETCPAK_BENCH_ETC2_RGB_NO_HEURISTICS: DecodeRGB(src, dst, w, h); break;
        case ETCPAK_BENCH_ETC2_RGBA:
        case ETCPAK_BENCH_ETC2_RGBA_NO_HEURISTICS: DecodeRGBA(src, dst, w, h); break;
        case ETCPAK_BENCH_EAC_R: DecodeR(src, dst, w, h); break;
        case ETCPAK_BENCH_EAC_RG: DecodeRG(src, dst, w, h); break;
        case ETCPAK_BENCH_BC1: DecodeBc1(src, dst, w, h); break;
        case ETCPAK_BENCH_BC3: DecodeBc3(src, dst, w, h); break;
        case ETCPAK_BENCH_BC4: DecodeBc4(src, dst, w, h); break;
        case ETCPAK_BENCH_BC5: DecodeBc5(src, dst, w, h); break;
        case ETCPAK_BENCH_BC7: DecodeBc7(src, dst, w, h); break;
    }
}

}
