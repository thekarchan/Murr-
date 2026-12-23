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

typedef struct MRSpeakerExtractor MRSpeakerExtractor;

MRSpeakerExtractor * _Nullable MRSpeakerCreate(const char * _Nonnull libraryPath, const char * _Nonnull model);
void MRSpeakerDestroy(MRSpeakerExtractor * _Nonnull extractor);
int32_t MRSpeakerDim(MRSpeakerExtractor * _Nonnull extractor);
int32_t MRSpeakerExtract(MRSpeakerExtractor * _Nonnull extractor, const float * _Nonnull samples, int32_t count,
                         float * _Nonnull outEmbedding, int32_t maxDim);
