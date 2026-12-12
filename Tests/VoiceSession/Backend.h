#include "transcribe.h"
#include "transcribe/whisper.h"

void fail_next_gpu_and_cpu(void);
void set_recognized_phrase(const char *text);
int native_loads(void);
int native_frees(void);
