#include <stdint.h>
#include <stddef.h>

typedef int32_t (*tinySREncode)(size_t language, const float *features, size_t frames,
                               float *output, size_t rows);
void tinysr_set_encoder(tinySREncode encode);
