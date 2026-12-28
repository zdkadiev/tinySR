#include <stdint.h>
#include <stddef.h>

typedef int32_t (*KeyMicEncode)(size_t language, const float *features, size_t frames,
                               float *output, size_t rows);
void keymic_set_encoder(KeyMicEncode encode);
