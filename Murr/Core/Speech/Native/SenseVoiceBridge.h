#include <stdint.h>

typedef struct MRVoiceDecoder MRVoiceDecoder;
typedef struct {
    char * _Nullable text;
    char * _Nullable language;
    float firstWord;
} MRVoiceResult;

MRVoiceDecoder * _Nullable MRVoiceCreate(const char * _Nonnull libraryPath, const char * _Nonnull model,
                                          const char * _Nonnull tokens, const char * _Nonnull language);
void MRVoiceDestroy(MRVoiceDecoder * _Nonnull decoder);
MRVoiceResult MRVoiceDecode(MRVoiceDecoder * _Nonnull decoder, const float * _Nonnull samples, int32_t count);
void MRVoiceFreeResult(MRVoiceResult result);
