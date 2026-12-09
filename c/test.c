/* Uses the C API as a C program would, linked against the static library. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "texzel.h"

static int failures = 0;

#define CHECK(cond)                                                       \
    do {                                                                  \
        if (!(cond)) {                                                    \
            fprintf(stderr, "%s:%d: failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                   \
        }                                                                 \
    } while (0)

#define CHECK_RESULT(call, want)                                                               \
    do {                                                                                       \
        texzel_result got_ = (call);                                                           \
        if (got_ != (want)) {                                                                  \
            fprintf(stderr, "%s:%d: %s gave %s, not %s\n", __FILE__, __LINE__, #call,           \
                    texzel_result_name(got_), texzel_result_name(want));                       \
            failures++;                                                                        \
        }                                                                                      \
    } while (0)

int main(void) {
    CHECK(texzel_api_version() == TEXZEL_API_VERSION);
    CHECK(strcmp(texzel_format_name(TEXZEL_FORMAT_BC7_SRGB), "bc7_srgb") == 0);
    CHECK(texzel_format_from_name("bc7_srgb") == TEXZEL_FORMAT_BC7_SRGB);
    CHECK(texzel_format_from_name("bc7") == TEXZEL_FORMAT_NONE);
    CHECK(texzel_format_name(TEXZEL_FORMAT_NONE) == NULL);
    CHECK(texzel_format_from_vulkan(texzel_format_to_vulkan(TEXZEL_FORMAT_BC5_UNORM)) == TEXZEL_FORMAT_BC5_UNORM);
    CHECK(texzel_format_from_dxgi(texzel_format_to_dxgi(TEXZEL_FORMAT_BC1_RGBA_SRGB)) == TEXZEL_FORMAT_BC1_RGBA_SRGB);
    CHECK(texzel_format_size(TEXZEL_FORMAT_BC7_UNORM, 8, 8, 1) == 64);
    uint32_t bw = 0, bh = 0, bb = 0;
    CHECK_RESULT(texzel_format_block(TEXZEL_FORMAT_ASTC_8X5_UNORM, &bw, &bh, &bb), TEXZEL_OK);
    CHECK(bw == 8 && bh == 5 && bb == 16);

    /* An 8 x 8 gradient, half of it clear */
    enum { side = 8 };
    uint8_t pixels[side * side * 4];
    for (int y = 0; y < side; y++) {
        for (int x = 0; x < side; x++) {
            uint8_t *p = &pixels[(y * side + x) * 4];
            p[0] = (uint8_t)(x * 32);
            p[1] = (uint8_t)(y * 32);
            p[2] = 128;
            p[3] = x < side / 2 ? 255 : 0;
        }
    }
    texzel_texture *image = NULL;
    CHECK_RESULT(texzel_texture_from_pixels(side, side, TEXZEL_PIXELS_RGBA8, 1, pixels, sizeof pixels, &image), TEXZEL_OK);

    /* BC7 with a full chain */
    texzel_convert_options convert = TEXZEL_CONVERT_OPTIONS_INIT;
    convert.format = TEXZEL_FORMAT_BC7_SRGB;
    convert.levels = TEXZEL_LEVELS_FULL;
    texzel_texture *bc7 = NULL;
    CHECK_RESULT(texzel_convert(image, &convert, &bc7), TEXZEL_OK);
    texzel_shape shape;
    texzel_texture_shape(bc7, &shape);
    CHECK(shape.format == TEXZEL_FORMAT_BC7_SRGB);
    CHECK(shape.width == side && shape.height == side && shape.levels == 4);
    CHECK(shape.dimension == TEXZEL_DIMENSION_2D && shape.cube == 0);

    /* Through a DDS file and back */
    texzel_bytes dds = {0};
    CHECK_RESULT(texzel_write(bc7, TEXZEL_FILE_DDS, NULL, &dds), TEXZEL_OK);
    CHECK(texzel_file_kind(dds.data, dds.len) == TEXZEL_FILE_DDS);
    texzel_texture *back = NULL;
    texzel_read_options read = TEXZEL_READ_OPTIONS_INIT;
    CHECK_RESULT(texzel_read(dds.data, dds.len, &read, &back), TEXZEL_OK);
    texzel_bytes_free(&dds);
    CHECK(dds.data == NULL && dds.len == 0);
    texzel_shape back_shape;
    texzel_texture_shape(back, &back_shape);
    CHECK(memcmp(&shape, &back_shape, sizeof shape) == 0);

    /* Decoded, the visible half is close to what went in */
    uint8_t decoded[side * side * 4];
    CHECK(texzel_pixels_size(TEXZEL_PIXELS_RGBA8, side, side, 1) == sizeof decoded);
    CHECK_RESULT(texzel_decode_surface(back, 0, 0, TEXZEL_PIXELS_RGBA8, decoded, sizeof decoded, 0), TEXZEL_OK);
    int worst = 0;
    for (int i = 0; i < side * side * 4; i++) {
        if (pixels[(i / 4) * 4 + 3] == 0) continue;
        int d = abs((int)decoded[i] - (int)pixels[i]);
        if (d > worst) worst = d;
    }
    CHECK(worst <= 8);

    /* The smallest mip as a PNG */
    texzel_write_options write = TEXZEL_WRITE_OPTIONS_INIT;
    write.level = 3;
    texzel_bytes png = {0};
    CHECK_RESULT(texzel_write(back, TEXZEL_FILE_PNG, &write, &png), TEXZEL_OK);
    CHECK(texzel_file_kind(png.data, png.len) == TEXZEL_FILE_PNG);
    texzel_bytes_free(&png);

    /* Surfaces change in place and encode from pixels */
    void *surface = NULL;
    size_t surface_len = 0;
    CHECK_RESULT(texzel_texture_surface(bc7, 0, 1, &surface, &surface_len), TEXZEL_OK);
    CHECK(surface != NULL && surface_len == 16);
    float grey[4 * 4 * 4];
    for (int i = 0; i < 4 * 4 * 4; i++) grey[i] = 0.5f;
    CHECK_RESULT(texzel_encode_surface(bc7, 0, 1, TEXZEL_PIXELS_RGBA32F, grey, sizeof grey, NULL), TEXZEL_OK);

    /* Failures say why */
    texzel_texture *none = NULL;
    texzel_convert_options astc = TEXZEL_CONVERT_OPTIONS_INIT;
    astc.format = TEXZEL_FORMAT_ASTC_4X4_SRGB;
    CHECK_RESULT(texzel_convert(image, &astc, &none), TEXZEL_ERROR_UNSUPPORTED);
    texzel_convert_options unsized = {0};
    CHECK_RESULT(texzel_convert(image, &unsized, &none), TEXZEL_ERROR_INVALID_ARGUMENT);
    write.level = 4;
    CHECK_RESULT(texzel_write(back, TEXZEL_FILE_PNG, &write, &png), TEXZEL_ERROR_OUT_OF_RANGE);
    CHECK_RESULT(texzel_read("not a texture", 13, NULL, &none), TEXZEL_ERROR_UNSUPPORTED);
    CHECK_RESULT(texzel_decode_surface(back, 0, 0, TEXZEL_PIXELS_RGBA8, decoded, 3, 1), TEXZEL_ERROR_BUFFER_TOO_SMALL);
    CHECK(none == NULL);

    texzel_texture_free(back);
    texzel_texture_free(bc7);
    texzel_texture_free(image);
    texzel_texture_free(NULL);

    if (failures == 0) printf("texzel C API: all passed\n");
    return failures == 0 ? 0 : 1;
}
