#include "Backend.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// A real TranscribeBridge is exercised against this deterministic in-process backend.
// The callback can park inference while the main thread changes preferences.
extern void voice_test_recognizing(void);
extern void voice_test_loading(void);
static atomic_int loads, frees;
static atomic_bool fail_gpu, fail_cpu;
static const char *phrase = "testing";
// Only changed between completed sessions. An empty override restores the
// per-sample fixture used by the queue tests.
static char override_phrase[1024];
void set_recognized_phrase(const char *text) {
    size_t bytes = strlen(text) + 1;
    if (bytes > sizeof override_phrase) abort();
    memcpy(override_phrase, text, bytes);
}
void fail_next_gpu_and_cpu(void) { fail_gpu = true; }
int native_loads(void) { return loads; }
int native_frees(void) { return frees; }

transcribe_status transcribe_model_load_file(const char *path, const struct transcribe_model_load_params *params,
                                              struct transcribe_model **out_model) {
    ++loads;
    voice_test_loading();
    if (fail_cpu) {
        if (params->backend != TRANSCRIBE_BACKEND_CPU) abort();
        fail_cpu = false;
        return TRANSCRIBE_ERR_BACKEND;
    }
    *out_model = malloc(1);
    return TRANSCRIBE_OK;
}
transcribe_status transcribe_session_init(struct transcribe_model *model,
                                          const struct transcribe_session_params *params,
                                          struct transcribe_session **out_session) {
    *out_session = malloc(1);
    return TRANSCRIBE_OK;
}
void transcribe_model_free(struct transcribe_model *model) { free(model); ++frees; }
void transcribe_session_free(struct transcribe_session *session) { free(session); }
transcribe_status transcribe_run(struct transcribe_session *session, const float *pcm, int n_samples,
                                 const struct transcribe_run_params *params) {
    if (fail_gpu) {
        fail_gpu = false;
        fail_cpu = true;
        return TRANSCRIBE_ERR_BACKEND;
    }
    phrase = n_samples && pcm[0] == .25f ? "first" : n_samples && pcm[0] == .75f ? "second" : "testing";
    voice_test_recognizing();
    return TRANSCRIBE_OK;
}
const char *transcribe_full_text(const struct transcribe_session *s) {
    return override_phrase[0] ? override_phrase : phrase;
}
const char *transcribe_model_backend(const struct transcribe_model *model) { return "Metal"; }
const char *transcribe_status_string(int status) { return "synthetic backend failure"; }
const char *transcribe_model_arch_string(const struct transcribe_model *model) { return NULL; }
const char *transcribe_model_variant_string(const struct transcribe_model *model) { return NULL; }
const char *transcribe_detected_language(const struct transcribe_session *s) { return NULL; }
bool transcribe_model_accepts_ext_kind(const struct transcribe_model *model, transcribe_ext_slot slot, uint32_t kind) { return false; }
bool transcribe_model_supports(const struct transcribe_model *model, transcribe_feature feature) { return false; }
bool transcribe_was_aborted(const struct transcribe_session *s) { return false; }
bool transcribe_was_truncated(const struct transcribe_session *s) { return false; }
void transcribe_set_abort_callback(struct transcribe_session *s, transcribe_abort_callback cb, void *data) {}
transcribe_status transcribe_init_backends_default(void) { return TRANSCRIBE_OK; }
transcribe_status transcribe_model_get_capabilities(const struct transcribe_model *model, struct transcribe_capabilities *caps) { return TRANSCRIBE_OK; }
transcribe_status transcribe_session_get_limits(const struct transcribe_session *s, struct transcribe_session_limits *out) { return TRANSCRIBE_OK; }
void transcribe_model_load_params_init(struct transcribe_model_load_params *p) {}
void transcribe_session_params_init(struct transcribe_session_params *p) {}
void transcribe_session_limits_init(struct transcribe_session_limits *p) {}
void transcribe_capabilities_init(struct transcribe_capabilities *p) {}
void transcribe_run_params_init(struct transcribe_run_params *p) {}
void transcribe_whisper_run_ext_init(struct transcribe_whisper_run_ext *p) {}
void transcribe_stream_params_init(struct transcribe_stream_params *p) {}
void transcribe_stream_update_init(struct transcribe_stream_update *p) {}
void transcribe_stream_text_init(struct transcribe_stream_text *p) {}
void transcribe_stream_reset(struct transcribe_session *s) {}
enum transcribe_stream_state transcribe_stream_get_state(const struct transcribe_session *s) { return TRANSCRIBE_STREAM_IDLE; }
transcribe_status transcribe_stream_begin(struct transcribe_session *s, const struct transcribe_run_params *p,
                                         const struct transcribe_stream_params *params) { abort(); }
transcribe_status transcribe_stream_feed(struct transcribe_session *s, const float *pcm, int n, struct transcribe_stream_update *u) { abort(); }
transcribe_status transcribe_stream_finalize(struct transcribe_session *s, struct transcribe_stream_update *u) { abort(); }
transcribe_status transcribe_stream_get_text(const struct transcribe_session *s, struct transcribe_stream_text *out) { abort(); }
