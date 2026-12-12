/*
 * texzel: read, convert and write GPU textures.
 *
 * Every function that can fail returns a texzel_result, TEXZEL_OK on success. Textures and byte
 * buffers texzel makes are freed with texzel_texture_free and texzel_bytes_free.
 *
 * Options structs start with their size, so they can grow without breaking callers. Start them
 * from the matching _INIT macro, which sets it and leaves the rest 0, the defaults. In C++ before
 * C++20, zero one and set its size. Passing NULL for options takes the defaults too.
 *
 * Calls that encode or decode spread the work over a thread pool texzel makes the first time it's
 * needed and keeps, unless their options ask for one thread. Every function is safe to call from
 * any thread, on different textures.
 *
 * The API may change until texzel 1.0.
 */

#ifndef TEXZEL_H
#define TEXZEL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && defined(TEXZEL_SHARED)
#define TEXZEL_API __declspec(dllimport)
#else
#define TEXZEL_API
#endif

/* Bumped with every change to this header that breaks callers. */
#define TEXZEL_API_VERSION 1

typedef enum texzel_result {
    TEXZEL_OK = 0,
    TEXZEL_ERROR_OUT_OF_MEMORY = 1,
    /* A null pointer, unknown value, or an options size of 0 */
    TEXZEL_ERROR_INVALID_ARGUMENT = 2,
    /* Not a file of its kind, or one that's cut short or doesn't add up */
    TEXZEL_ERROR_INVALID_FILE = 3,
    /* Bigger than texzel_read_options allow */
    TEXZEL_ERROR_TOO_BIG = 4,
    /* A format or file texzel doesn't handle there, like encoding ASTC */
    TEXZEL_ERROR_UNSUPPORTED = 5,
    /* Sizes, counts or flags that don't go together, like a cube that isn't square */
    TEXZEL_ERROR_INVALID_SHAPE = 6,
    /* A surface past the last item or level */
    TEXZEL_ERROR_OUT_OF_RANGE = 7,
    /* A buffer given is smaller than the call needs */
    TEXZEL_ERROR_BUFFER_TOO_SMALL = 8,
    TEXZEL_ERROR_FAILED = 9
} texzel_result;

/* A texture: its shape and bytes. */
typedef struct texzel_texture texzel_texture;

/* Formats, named like Vulkan's. Their numbers never change. */
typedef uint32_t texzel_format;
enum {
    TEXZEL_FORMAT_NONE = 0,
    TEXZEL_FORMAT_R8_UNORM = 1,
    TEXZEL_FORMAT_R8_SNORM = 2,
    TEXZEL_FORMAT_R8_UINT = 3,
    TEXZEL_FORMAT_R8_SINT = 4,
    TEXZEL_FORMAT_R8_SRGB = 5,
    TEXZEL_FORMAT_R8G8_UNORM = 6,
    TEXZEL_FORMAT_R8G8_SNORM = 7,
    TEXZEL_FORMAT_R8G8_UINT = 8,
    TEXZEL_FORMAT_R8G8_SINT = 9,
    TEXZEL_FORMAT_R8G8_SRGB = 10,
    TEXZEL_FORMAT_R8G8B8_UNORM = 11,
    TEXZEL_FORMAT_R8G8B8_SNORM = 12,
    TEXZEL_FORMAT_R8G8B8_SRGB = 13,
    TEXZEL_FORMAT_B8G8R8_UNORM = 14,
    TEXZEL_FORMAT_B8G8R8_SRGB = 15,
    TEXZEL_FORMAT_R8G8B8A8_UNORM = 16,
    TEXZEL_FORMAT_R8G8B8A8_SNORM = 17,
    TEXZEL_FORMAT_R8G8B8A8_UINT = 18,
    TEXZEL_FORMAT_R8G8B8A8_SINT = 19,
    TEXZEL_FORMAT_R8G8B8A8_SRGB = 20,
    TEXZEL_FORMAT_B8G8R8A8_UNORM = 21,
    TEXZEL_FORMAT_B8G8R8A8_SRGB = 22,
    TEXZEL_FORMAT_B8G8R8X8_UNORM = 23,
    TEXZEL_FORMAT_B8G8R8X8_SRGB = 24,
    TEXZEL_FORMAT_A8_UNORM = 25,
    TEXZEL_FORMAT_R16_UNORM = 26,
    TEXZEL_FORMAT_R16_SNORM = 27,
    TEXZEL_FORMAT_R16_UINT = 28,
    TEXZEL_FORMAT_R16_SINT = 29,
    TEXZEL_FORMAT_R16_SFLOAT = 30,
    TEXZEL_FORMAT_R16G16_UNORM = 31,
    TEXZEL_FORMAT_R16G16_SNORM = 32,
    TEXZEL_FORMAT_R16G16_UINT = 33,
    TEXZEL_FORMAT_R16G16_SINT = 34,
    TEXZEL_FORMAT_R16G16_SFLOAT = 35,
    TEXZEL_FORMAT_R16G16B16_SFLOAT = 36,
    TEXZEL_FORMAT_R16G16B16A16_UNORM = 37,
    TEXZEL_FORMAT_R16G16B16A16_SNORM = 38,
    TEXZEL_FORMAT_R16G16B16A16_UINT = 39,
    TEXZEL_FORMAT_R16G16B16A16_SINT = 40,
    TEXZEL_FORMAT_R16G16B16A16_SFLOAT = 41,
    TEXZEL_FORMAT_R32_UINT = 42,
    TEXZEL_FORMAT_R32_SINT = 43,
    TEXZEL_FORMAT_R32_SFLOAT = 44,
    TEXZEL_FORMAT_R32G32_UINT = 45,
    TEXZEL_FORMAT_R32G32_SINT = 46,
    TEXZEL_FORMAT_R32G32_SFLOAT = 47,
    TEXZEL_FORMAT_R32G32B32_UINT = 48,
    TEXZEL_FORMAT_R32G32B32_SINT = 49,
    TEXZEL_FORMAT_R32G32B32_SFLOAT = 50,
    TEXZEL_FORMAT_R32G32B32A32_UINT = 51,
    TEXZEL_FORMAT_R32G32B32A32_SINT = 52,
    TEXZEL_FORMAT_R32G32B32A32_SFLOAT = 53,
    TEXZEL_FORMAT_R4G4B4A4_UNORM = 54,
    TEXZEL_FORMAT_B4G4R4A4_UNORM = 55,
    TEXZEL_FORMAT_A4R4G4B4_UNORM = 56,
    TEXZEL_FORMAT_R5G6B5_UNORM = 57,
    TEXZEL_FORMAT_B5G6R5_UNORM = 58,
    TEXZEL_FORMAT_R5G5B5A1_UNORM = 59,
    TEXZEL_FORMAT_B5G5R5A1_UNORM = 60,
    TEXZEL_FORMAT_A1R5G5B5_UNORM = 61,
    TEXZEL_FORMAT_A2B10G10R10_UNORM = 62,
    TEXZEL_FORMAT_A2B10G10R10_UINT = 63,
    TEXZEL_FORMAT_B10G11R11_UFLOAT = 64,
    TEXZEL_FORMAT_E5B9G9R9_UFLOAT = 65,
    TEXZEL_FORMAT_D16_UNORM = 66,
    TEXZEL_FORMAT_D32_SFLOAT = 67,
    TEXZEL_FORMAT_D24_UNORM_S8_UINT = 68,
    TEXZEL_FORMAT_D32_SFLOAT_S8_UINT = 69,
    TEXZEL_FORMAT_R10G10B10_XR_BIAS_A2_UNORM = 70,
    TEXZEL_FORMAT_R8G8_B8G8_UNORM = 71,
    TEXZEL_FORMAT_G8R8_G8B8_UNORM = 72,
    TEXZEL_FORMAT_YUY2 = 73,
    TEXZEL_FORMAT_Y210 = 74,
    TEXZEL_FORMAT_Y216 = 75,
    TEXZEL_FORMAT_AYUV = 76,
    TEXZEL_FORMAT_Y410 = 77,
    TEXZEL_FORMAT_Y416 = 78,
    TEXZEL_FORMAT_AI44 = 79,
    TEXZEL_FORMAT_IA44 = 80,
    TEXZEL_FORMAT_P8 = 81,
    TEXZEL_FORMAT_A8P8 = 82,
    TEXZEL_FORMAT_BC1_RGBA_UNORM = 83,
    TEXZEL_FORMAT_BC1_RGBA_SRGB = 84,
    TEXZEL_FORMAT_BC1_RGB_UNORM = 85,
    TEXZEL_FORMAT_BC1_RGB_SRGB = 86,
    TEXZEL_FORMAT_BC2_UNORM = 87,
    TEXZEL_FORMAT_BC2_SRGB = 88,
    TEXZEL_FORMAT_BC3_UNORM = 89,
    TEXZEL_FORMAT_BC3_SRGB = 90,
    TEXZEL_FORMAT_BC4_UNORM = 91,
    TEXZEL_FORMAT_BC4_SNORM = 92,
    TEXZEL_FORMAT_BC5_UNORM = 93,
    TEXZEL_FORMAT_BC5_SNORM = 94,
    TEXZEL_FORMAT_BC6H_UFLOAT = 95,
    TEXZEL_FORMAT_BC6H_SFLOAT = 96,
    TEXZEL_FORMAT_BC7_UNORM = 97,
    TEXZEL_FORMAT_BC7_SRGB = 98,
    TEXZEL_FORMAT_ETC2_R8G8B8_UNORM = 99,
    TEXZEL_FORMAT_ETC2_R8G8B8_SRGB = 100,
    TEXZEL_FORMAT_ETC2_R8G8B8A1_UNORM = 101,
    TEXZEL_FORMAT_ETC2_R8G8B8A1_SRGB = 102,
    TEXZEL_FORMAT_ETC2_R8G8B8A8_UNORM = 103,
    TEXZEL_FORMAT_ETC2_R8G8B8A8_SRGB = 104,
    TEXZEL_FORMAT_EAC_R11_UNORM = 105,
    TEXZEL_FORMAT_EAC_R11_SNORM = 106,
    TEXZEL_FORMAT_EAC_R11G11_UNORM = 107,
    TEXZEL_FORMAT_EAC_R11G11_SNORM = 108,
    TEXZEL_FORMAT_ASTC_4X4_UNORM = 109,
    TEXZEL_FORMAT_ASTC_4X4_SRGB = 110,
    TEXZEL_FORMAT_ASTC_4X4_SFLOAT = 111,
    TEXZEL_FORMAT_ASTC_5X4_UNORM = 112,
    TEXZEL_FORMAT_ASTC_5X4_SRGB = 113,
    TEXZEL_FORMAT_ASTC_5X4_SFLOAT = 114,
    TEXZEL_FORMAT_ASTC_5X5_UNORM = 115,
    TEXZEL_FORMAT_ASTC_5X5_SRGB = 116,
    TEXZEL_FORMAT_ASTC_5X5_SFLOAT = 117,
    TEXZEL_FORMAT_ASTC_6X5_UNORM = 118,
    TEXZEL_FORMAT_ASTC_6X5_SRGB = 119,
    TEXZEL_FORMAT_ASTC_6X5_SFLOAT = 120,
    TEXZEL_FORMAT_ASTC_6X6_UNORM = 121,
    TEXZEL_FORMAT_ASTC_6X6_SRGB = 122,
    TEXZEL_FORMAT_ASTC_6X6_SFLOAT = 123,
    TEXZEL_FORMAT_ASTC_8X5_UNORM = 124,
    TEXZEL_FORMAT_ASTC_8X5_SRGB = 125,
    TEXZEL_FORMAT_ASTC_8X5_SFLOAT = 126,
    TEXZEL_FORMAT_ASTC_8X6_UNORM = 127,
    TEXZEL_FORMAT_ASTC_8X6_SRGB = 128,
    TEXZEL_FORMAT_ASTC_8X6_SFLOAT = 129,
    TEXZEL_FORMAT_ASTC_8X8_UNORM = 130,
    TEXZEL_FORMAT_ASTC_8X8_SRGB = 131,
    TEXZEL_FORMAT_ASTC_8X8_SFLOAT = 132,
    TEXZEL_FORMAT_ASTC_10X5_UNORM = 133,
    TEXZEL_FORMAT_ASTC_10X5_SRGB = 134,
    TEXZEL_FORMAT_ASTC_10X5_SFLOAT = 135,
    TEXZEL_FORMAT_ASTC_10X6_UNORM = 136,
    TEXZEL_FORMAT_ASTC_10X6_SRGB = 137,
    TEXZEL_FORMAT_ASTC_10X6_SFLOAT = 138,
    TEXZEL_FORMAT_ASTC_10X8_UNORM = 139,
    TEXZEL_FORMAT_ASTC_10X8_SRGB = 140,
    TEXZEL_FORMAT_ASTC_10X8_SFLOAT = 141,
    TEXZEL_FORMAT_ASTC_10X10_UNORM = 142,
    TEXZEL_FORMAT_ASTC_10X10_SRGB = 143,
    TEXZEL_FORMAT_ASTC_10X10_SFLOAT = 144,
    TEXZEL_FORMAT_ASTC_12X10_UNORM = 145,
    TEXZEL_FORMAT_ASTC_12X10_SRGB = 146,
    TEXZEL_FORMAT_ASTC_12X10_SFLOAT = 147,
    TEXZEL_FORMAT_ASTC_12X12_UNORM = 148,
    TEXZEL_FORMAT_ASTC_12X12_SRGB = 149,
    TEXZEL_FORMAT_ASTC_12X12_SFLOAT = 150
};

typedef enum texzel_file {
    TEXZEL_FILE_NONE = 0,
    TEXZEL_FILE_DDS = 1,
    TEXZEL_FILE_KTX2 = 2,
    TEXZEL_FILE_PNG = 3,
    TEXZEL_FILE_BMP = 4,
    TEXZEL_FILE_TGA = 5,
    TEXZEL_FILE_EXR = 6,
    /* Read only */
    TEXZEL_FILE_JPEG = 7
} texzel_file;

/* Pixels handed to and from texzel, red, green, blue then alpha. */
typedef enum texzel_pixels {
    TEXZEL_PIXELS_RGBA8 = 1,
    /* IEEE half floats */
    TEXZEL_PIXELS_RGBA16F = 2,
    TEXZEL_PIXELS_RGBA32F = 3
} texzel_pixels;

enum {
    /* 2D, or 3D if depth is over 1 */
    TEXZEL_DIMENSION_DEFAULT = 0,
    TEXZEL_DIMENSION_1D = 1,
    TEXZEL_DIMENSION_2D = 2,
    TEXZEL_DIMENSION_3D = 3
};

enum {
    TEXZEL_ALPHA_UNKNOWN = 0,
    TEXZEL_ALPHA_STRAIGHT = 1,
    TEXZEL_ALPHA_PREMULTIPLIED = 2,
    TEXZEL_ALPHA_OPAQUE = 3,
    /* Alpha holds something else, like a mask */
    TEXZEL_ALPHA_CUSTOM = 4
};

/* A texture's format, size and parts. Given to texzel, 0 means 1 for depth, levels and layers. */
typedef struct texzel_shape {
    texzel_format format;
    uint32_t width;
    uint32_t height;
    /* Over 1 only for 3D textures */
    uint32_t depth;
    /* Mips, the full size first */
    uint32_t levels;
    /* Array layers, or cubes in a cube array */
    uint32_t layers;
    /* TEXZEL_DIMENSION_ */
    uint32_t dimension;
    /* 1 if each layer is six faces: +X, -X, +Y, -Y, +Z, -Z */
    uint32_t cube;
    /* TEXZEL_ALPHA_ */
    uint32_t alpha;
} texzel_shape;

/* Bytes texzel made. Free them with texzel_bytes_free. */
typedef struct texzel_bytes {
    uint8_t *data;
    size_t len;
} texzel_bytes;

typedef struct texzel_read_options {
    size_t size;
    /* Wider, taller or deeper files are refused before decoding. 0 for 16384 */
    uint32_t max_side;
    /* Textures holding more are refused too. 0 for 4 GiB */
    uint64_t max_bytes;
} texzel_read_options;

#define TEXZEL_READ_OPTIONS_INIT {.size = sizeof(texzel_read_options)}

enum {
    /* A full mip chain, for texzel_convert_options.levels */
    TEXZEL_LEVELS_FULL = 0xFFFFFFFFu,
    /* Fill every empty texel, for texzel_convert_options.dilate */
    TEXZEL_DILATE_ALL = 0xFFFFFFFFu
};

enum {
    TEXZEL_NORMALS_NONE = 0,
    /* RGB holds XYZ */
    TEXZEL_NORMALS_XYZ = 1,
    /* RG holds XY, and Z is rebuilt into blue */
    TEXZEL_NORMALS_XY = 2
};

enum {
    /* From the data: sRGB formats and files in linear light, the rest as stored */
    TEXZEL_MIP_SRGB_AUTO = 0,
    TEXZEL_MIP_SRGB_YES = 1,
    TEXZEL_MIP_SRGB_NO = 2
};

enum {
    /* BC6 and BC7 speed against quality. Default is basic. */
    TEXZEL_QUALITY_DEFAULT = 0,
    TEXZEL_QUALITY_FAST = 1,
    TEXZEL_QUALITY_BASIC = 2,
    TEXZEL_QUALITY_SLOW = 3
};

/* What texzel_convert does. Edits come first, dilating then swizzling, then colour, alpha, mips
 * and encoding. Encoding with texzel_encode_surface uses quality, opaque and one_thread. */
typedef struct texzel_convert_options {
    size_t size;
    /* The format to write. 0 keeps the texture's */
    texzel_format format;
    /* Levels to make. 0 keeps the texture's, unless mip options below are set, which remake its
     * chain, or a full one if it has none. TEXZEL_LEVELS_FULL for a full chain */
    uint32_t levels;
    /* TEXZEL_NORMALS_: mips renormalize normals */
    uint32_t normals;
    /* Over 0 makes alpha a cutout at this value, and each mip keeps the first's share above it */
    float alpha_cutoff;
    /* TEXZEL_MIP_SRGB_: average mips in linear light, or as stored */
    uint32_t mip_srgb;
    /* 1 keeps mips' clear texels' colour, instead of spreading neighbours into them */
    uint32_t mip_no_bleed;
    /* 1 multiplies colour by alpha */
    uint32_t premultiply;
    /* 1 keeps values as stored, not converting between sRGB and linear light where formats differ */
    uint32_t keep_values;
    /* TEXZEL_QUALITY_ */
    uint32_t quality;
    /* 1 for BC7 to spend every bit on colour */
    uint32_t opaque;
    /* Rings of empty texels to give their kept neighbours' colour, or TEXZEL_DILATE_ALL. 0 for none */
    uint32_t dilate;
    /* 1 for texels of dilate_key's colour to be empty, not clear ones */
    uint32_t dilate_use_key;
    /* Red, green and blue from 0 to 1 */
    float dilate_key[3];
    /* Each channel from r, g, b, a, 0 or 1, like "bgra". All 0 for none */
    char swizzle[4];
    /* 1 to work on the calling thread only */
    uint32_t one_thread;
} texzel_convert_options;

#define TEXZEL_CONVERT_OPTIONS_INIT {.size = sizeof(texzel_convert_options)}

typedef struct texzel_write_options {
    size_t size;
    /* 1 for a DX10 header, as some formats need, even where a legacy one would do */
    uint32_t dds_dx10;
    /* 1 to compress KTX2 levels with zlib */
    uint32_t ktx2_zlib;
    /* 1 for TGA without run length encoding */
    uint32_t tga_no_rle;
    /* 1 for EXR as 32 bit floats instead of halves */
    uint32_t exr_float;
    /* PNG, BMP, TGA and EXR take one surface: this item, layer * 6 + face for cubes */
    uint32_t item;
    uint32_t level;
    /* And slice, for volumes */
    uint32_t slice;
} texzel_write_options;

#define TEXZEL_WRITE_OPTIONS_INIT {.size = sizeof(texzel_write_options)}

/* TEXZEL_API_VERSION, as built. */
TEXZEL_API uint32_t texzel_api_version(void);

/* The result's name, like "TEXZEL_ERROR_TOO_BIG". */
TEXZEL_API const char *texzel_result_name(texzel_result result);

/* What a file's bytes look like, or TEXZEL_FILE_NONE. */
TEXZEL_API texzel_file texzel_file_kind(const void *bytes, size_t len);

/* Any file texzel reads, whole. The texture's a copy, so bytes can be freed after. Images are
 * one level of r8g8b8a8_srgb, or r32g32b32a32_sfloat for EXR. */
TEXZEL_API texzel_result texzel_read(const void *bytes, size_t len, const texzel_read_options *options, texzel_texture **out);

/* A texture of `shape`, its bytes all 0. */
TEXZEL_API texzel_result texzel_texture_create(const texzel_shape *shape, texzel_texture **out);

/* A one level 2D texture of `pixels`: r8g8b8a8_unorm, or r8g8b8a8_srgb if `srgb` is 1, for RGBA8,
 * and r16g16b16a16_sfloat or r32g32b32a32_sfloat for floats. Convert it to compress it. */
TEXZEL_API texzel_result texzel_texture_from_pixels(uint32_t width, uint32_t height, texzel_pixels type, uint32_t srgb,
                                                    const void *pixels, size_t len, texzel_texture **out);

TEXZEL_API void texzel_texture_free(texzel_texture *texture);

TEXZEL_API void texzel_texture_shape(const texzel_texture *texture, texzel_shape *out);

/* One surface's bytes, in the texture's format, to read or change in place. */
TEXZEL_API texzel_result texzel_texture_surface(texzel_texture *texture, uint32_t item, uint32_t level, void **data, size_t *len);

/* Bytes `type` takes for width x height x depth pixels. */
TEXZEL_API size_t texzel_pixels_size(texzel_pixels type, uint32_t width, uint32_t height, uint32_t depth);

/* One surface as pixels into `out`, texzel_pixels_size of them for the level's size. sRGB stays
 * encoded. */
TEXZEL_API texzel_result texzel_decode_surface(const texzel_texture *texture, uint32_t item, uint32_t level, texzel_pixels type,
                                               void *out, size_t len, uint32_t one_thread);

/* Pixels the size of one surface, encoded into it in the texture's format. sRGB formats take sRGB
 * pixels. Only `options`' quality, opaque and one_thread are used. */
TEXZEL_API texzel_result texzel_encode_surface(texzel_texture *texture, uint32_t item, uint32_t level, texzel_pixels type,
                                               const void *pixels, size_t len, const texzel_convert_options *options);

/* `texture` as `options` ask, as a new texture. Untouched levels are copied, not re-encoded. */
TEXZEL_API texzel_result texzel_convert(const texzel_texture *texture, const texzel_convert_options *options, texzel_texture **out);

/* `texture` as a file. DDS and KTX2 hold all of it, images one surface, their colour moved to
 * what the file holds: linear light for EXR, sRGB for the rest. */
TEXZEL_API texzel_result texzel_write(const texzel_texture *texture, texzel_file file, const texzel_write_options *options, texzel_bytes *out);

/* Frees bytes texzel made, and zeroes them. */
TEXZEL_API void texzel_bytes_free(texzel_bytes *bytes);

/* The format's name, like "bc7_srgb", or NULL for none. */
TEXZEL_API const char *texzel_format_name(texzel_format format);

/* The format with this name, or TEXZEL_FORMAT_NONE. */
TEXZEL_API texzel_format texzel_format_from_name(const char *name);

/* Texels and bytes per block, 1 by 1 for uncompressed formats. */
TEXZEL_API texzel_result texzel_format_block(texzel_format format, uint32_t *width, uint32_t *height, uint32_t *bytes);

/* Bytes the format takes for width x height x depth texels, or 0 for no format. */
TEXZEL_API size_t texzel_format_size(texzel_format format, uint32_t width, uint32_t height, uint32_t depth);

/* VkFormat and DXGI_FORMAT numbers, 0 where there's none. */
TEXZEL_API uint32_t texzel_format_to_vulkan(texzel_format format);
TEXZEL_API texzel_format texzel_format_from_vulkan(uint32_t vk_format);
TEXZEL_API uint32_t texzel_format_to_dxgi(texzel_format format);
TEXZEL_API texzel_format texzel_format_from_dxgi(uint32_t dxgi_format);

#ifdef __cplusplus
}
#endif

#endif
