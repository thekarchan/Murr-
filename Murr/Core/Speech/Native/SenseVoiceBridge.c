#include "SenseVoiceBridge.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#include "../../../../Dependencies/Sherpa/c-api.h"
#pragma clang diagnostic pop
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct MRVoiceDecoder {
    void *library;
    const SherpaOnnxOfflineRecognizer *recognizer;
    __typeof__(&SherpaOnnxDestroyOfflineRecognizer) destroy;
    __typeof__(&SherpaOnnxCreateOfflineStream) createStream;
    __typeof__(&SherpaOnnxDestroyOfflineStream) destroyStream;
    __typeof__(&SherpaOnnxAcceptWaveformOffline) accept;
    __typeof__(&SherpaOnnxDecodeOfflineStream) decode;
    __typeof__(&SherpaOnnxGetOfflineStreamResult) result;
    __typeof__(&SherpaOnnxDestroyOfflineRecognizerResult) freeResult;
};

MRVoiceDecoder *MRVoiceCreate(const char *libraryPath, const char *model, const char *tokens, const char *language) {
    void *library = dlopen(libraryPath, RTLD_NOW | RTLD_LOCAL);
    if (!library) return NULL;
    MRVoiceDecoder *voice = calloc(1, sizeof(MRVoiceDecoder));
    if (!voice) {
        dlclose(library);
        return NULL;
    }
    voice->library = library;
    __typeof__(&SherpaOnnxCreateOfflineRecognizer) create = dlsym(library, "SherpaOnnxCreateOfflineRecognizer");
    voice->destroy = dlsym(library, "SherpaOnnxDestroyOfflineRecognizer");
    voice->createStream = dlsym(library, "SherpaOnnxCreateOfflineStream");
    voice->destroyStream = dlsym(library, "SherpaOnnxDestroyOfflineStream");
    voice->accept = dlsym(library, "SherpaOnnxAcceptWaveformOffline");
    voice->decode = dlsym(library, "SherpaOnnxDecodeOfflineStream");
    voice->result = dlsym(library, "SherpaOnnxGetOfflineStreamResult");
    voice->freeResult = dlsym(library, "SherpaOnnxDestroyOfflineRecognizerResult");
    if (!create || !voice->destroy || !voice->createStream || !voice->destroyStream ||
        !voice->accept || !voice->decode || !voice->result || !voice->freeResult) {
        MRVoiceDestroy(voice);
        return NULL;
    }

    SherpaOnnxOfflineRecognizerConfig config = {0};
    config.feat_config.sample_rate = 16000;
    config.feat_config.feature_dim = 80;
    config.model_config.sense_voice.model = model;
    config.model_config.sense_voice.language = language;
    config.model_config.sense_voice.use_itn = 1;
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    int32_t threads = cores >= 8 ? 6 : (cores >= 4 ? 4 : 2);
    config.model_config.tokens = tokens;
    config.model_config.num_threads = threads;
    config.model_config.provider = "cpu";
    config.model_config.model_type = "sense_voice";
    config.decoding_method = "greedy_search";
    voice->recognizer = create(&config);
    if (!voice->recognizer) {
        MRVoiceDestroy(voice);
        return NULL;
    }
    return voice;
}

void MRVoiceDestroy(MRVoiceDecoder *decoder) {
    if (decoder->recognizer) decoder->destroy(decoder->recognizer);
    dlclose(decoder->library);
    free(decoder);
}

MRVoiceResult MRVoiceDecode(MRVoiceDecoder *decoder, const float *samples, int32_t count) {
    MRVoiceResult result = {0};
    const SherpaOnnxOfflineStream *stream = decoder->createStream(decoder->recognizer);
    if (!stream) return result;
    decoder->accept(stream, 16000, samples, count);
    decoder->decode(decoder->recognizer, stream);
    const SherpaOnnxOfflineRecognizerResult *value = decoder->result(stream);
    if (value) {
        if (value->text) result.text = strdup(value->text);
        if (value->lang) result.language = strdup(value->lang);
        if (value->count > 0 && value->timestamps) result.firstWord = value->timestamps[0];
        decoder->freeResult(value);
    }
    decoder->destroyStream(stream);
    return result;
}

void MRVoiceFreeResult(MRVoiceResult result) {
    free(result.text);
    free(result.language);
}
