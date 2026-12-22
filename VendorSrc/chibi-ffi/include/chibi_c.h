#ifndef CHIBI_C_H
#define CHIBI_C_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct chibi_yomi chibi_yomi;
typedef struct chibi_tts chibi_tts;

#define CHIBI_OK             0
#define CHIBI_INVALID_INPUT  1
#define CHIBI_MODEL_ERROR    2
#define CHIBI_UNREADABLE     3
#define CHIBI_INFERENCE_ERR  4
#define CHIBI_INTERNAL_ERR   5

/*
 * All out parameters are required. The error slot is optional. Provide distinct,
 * writable output slots, disjoint from inputs. Supplied slots are cleared on
 * entry. On failure a supplied error slot receives an owned UTF-8 string.
 * Inputs must be readable for the specified length and arrays properly aligned.
 * Serialize all calls and destruction on each handle. Distinct handles are
 * independent. Unwinding panics are reported as CHIBI_INTERNAL_ERR.
 */

/* Copies the GGUF and loads the UTF-8 dictionary before returning. */
int32_t chibi_yomi_create(
    const uint8_t *gguf, size_t gguf_len,
    const uint8_t *words_tsv, size_t words_len,
    chibi_yomi **out, char **error);
void chibi_yomi_free(chibi_yomi *handle);

/* Pass one NFKC-normalized, trimmed sentence. NULL text is allowed at length 0. */
int32_t chibi_yomi_read_layer1(
    const chibi_yomi *handle,
    const uint8_t *text_utf8, size_t text_len,
    char **out_json, char **error);

/* Copies the GGUF before returning. Requires a 24 kHz model. */
int32_t chibi_tts_create(
    const uint8_t *gguf, size_t gguf_len,
    chibi_tts **out, char **error);
void chibi_tts_free(chibi_tts *handle);

int32_t chibi_tts_metadata(
    const chibi_tts *handle, char **out_json, char **error);

/* One utterance including boundary tokens. IDs and stress have equal length.
 * Output is 24 kHz mono. out_count is measured in samples. */
int32_t chibi_tts_synthesize(
    const chibi_tts *handle,
    const uint32_t *ids, size_t ids_len,
    const uint32_t *stress, size_t stress_len,
    uint32_t voice, float speed, float pitch_shift,
    float pitch_range, uint32_t seed,
    float **out_samples, size_t *out_count, char **error);

/* Release each owned value once using its matching chibi_*_free.
 * Samples require the original pointer and count. JSON and errors use
 * chibi_string_free. All free functions accept NULL. */
void chibi_samples_free(float *samples, size_t count);
void chibi_string_free(char *string);

#ifdef __cplusplus
}
#endif

#endif
