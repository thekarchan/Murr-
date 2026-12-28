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
        if (value->event) result.event = strdup(value->event);
        if (value->count > 0 && value->timestamps) result.firstWord = value->timestamps[0];
        decoder->freeResult(value);
    }
    decoder->destroyStream(stream);
    return result;
}

void MRVoiceFreeResult(MRVoiceResult result) {
    free(result.text);
    free(result.language);
    free(result.event);
}

struct MRSpeakerExtractor {
    void *library;
    const SherpaOnnxSpeakerEmbeddingExtractor *extractor;
    int32_t dim;
    __typeof__(&SherpaOnnxDestroySpeakerEmbeddingExtractor) destroy;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorCreateStream) createStream;
    __typeof__(&SherpaOnnxDestroyOnlineStream) destroyStream;
    __typeof__(&SherpaOnnxOnlineStreamAcceptWaveform) accept;
    __typeof__(&SherpaOnnxOnlineStreamInputFinished) finishInput;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorIsReady) isReady;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding) compute;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding) destroyEmbedding;
};

MRSpeakerExtractor *MRSpeakerCreate(const char *libraryPath, const char *model) {
    void *library = dlopen(libraryPath, RTLD_NOW | RTLD_LOCAL);
    if (!library) return NULL;
    MRSpeakerExtractor *speaker = calloc(1, sizeof(MRSpeakerExtractor));
    if (!speaker) {
        dlclose(library);
        return NULL;
    }
    speaker->library = library;
    __typeof__(&SherpaOnnxCreateSpeakerEmbeddingExtractor) create =
        dlsym(library, "SherpaOnnxCreateSpeakerEmbeddingExtractor");
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorDim) dim =
        dlsym(library, "SherpaOnnxSpeakerEmbeddingExtractorDim");
    speaker->destroy = dlsym(library, "SherpaOnnxDestroySpeakerEmbeddingExtractor");
    speaker->createStream = dlsym(library, "SherpaOnnxSpeakerEmbeddingExtractorCreateStream");
    speaker->destroyStream = dlsym(library, "SherpaOnnxDestroyOnlineStream");
    speaker->accept = dlsym(library, "SherpaOnnxOnlineStreamAcceptWaveform");
    speaker->finishInput = dlsym(library, "SherpaOnnxOnlineStreamInputFinished");
    speaker->isReady = dlsym(library, "SherpaOnnxSpeakerEmbeddingExtractorIsReady");
    speaker->compute = dlsym(library, "SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding");
    speaker->destroyEmbedding = dlsym(library, "SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding");
    if (!create || !dim || !speaker->destroy || !speaker->createStream || !speaker->destroyStream ||
        !speaker->accept || !speaker->finishInput || !speaker->isReady || !speaker->compute ||
        !speaker->destroyEmbedding) {
        MRSpeakerDestroy(speaker);
        return NULL;
    }

    SherpaOnnxSpeakerEmbeddingExtractorConfig config = {0};
    config.model = model;
    config.num_threads = 2;
    config.debug = 0;
    config.provider = "cpu";
    speaker->extractor = create(&config);
    if (!speaker->extractor) {
        MRSpeakerDestroy(speaker);
        return NULL;
    }
    speaker->dim = dim(speaker->extractor);
    if (speaker->dim <= 0) {
        MRSpeakerDestroy(speaker);
        return NULL;
    }
    return speaker;
}

void MRSpeakerDestroy(MRSpeakerExtractor *extractor) {
    if (extractor->extractor) extractor->destroy(extractor->extractor);
    dlclose(extractor->library);
    free(extractor);
}

int32_t MRSpeakerDim(MRSpeakerExtractor *extractor) {
    return extractor->dim;
}

int32_t MRSpeakerExtract(MRSpeakerExtractor *extractor, const float *samples, int32_t count,
                         float *outEmbedding, int32_t maxDim) {
    if (!extractor || !extractor->extractor || !samples || count <= 0 || !outEmbedding || maxDim < extractor->dim) {
        return 0;
    }
    const SherpaOnnxOnlineStream *stream = extractor->createStream(extractor->extractor);
    if (!stream) return 0;
    extractor->accept(stream, 16000, samples, count);
    extractor->finishInput(stream);
    int32_t written = 0;
    if (extractor->isReady(extractor->extractor, stream)) {
        const float *embedding = extractor->compute(extractor->extractor, stream);
        if (embedding) {
            memcpy(outEmbedding, embedding, (size_t)extractor->dim * sizeof(float));
            written = extractor->dim;
            extractor->destroyEmbedding(embedding);
        }
    }
    extractor->destroyStream(stream);
    return written;
}

struct MRVadDetector {
    void *library;
    const SherpaOnnxVoiceActivityDetector *vad;
    __typeof__(&SherpaOnnxDestroyVoiceActivityDetector) destroy;
    __typeof__(&SherpaOnnxVoiceActivityDetectorAcceptWaveform) accept;
    __typeof__(&SherpaOnnxVoiceActivityDetectorDetected) detected;
    __typeof__(&SherpaOnnxVoiceActivityDetectorEmpty) empty;
    __typeof__(&SherpaOnnxVoiceActivityDetectorClear) clear;
    __typeof__(&SherpaOnnxVoiceActivityDetectorReset) reset;
    float pending[512];
    int32_t pendingCount;
    int32_t lastDetected;
};

MRVadDetector *MRVadCreate(const char *libraryPath, const char *model, float threshold) {
    void *library = dlopen(libraryPath, RTLD_NOW | RTLD_LOCAL);
    if (!library) return NULL;
    MRVadDetector *detector = calloc(1, sizeof(MRVadDetector));
    if (!detector) {
        dlclose(library);
        return NULL;
    }
    detector->library = library;
    __typeof__(&SherpaOnnxCreateVoiceActivityDetector) create =
        dlsym(library, "SherpaOnnxCreateVoiceActivityDetector");
    detector->destroy = dlsym(library, "SherpaOnnxDestroyVoiceActivityDetector");
    detector->accept = dlsym(library, "SherpaOnnxVoiceActivityDetectorAcceptWaveform");
    detector->detected = dlsym(library, "SherpaOnnxVoiceActivityDetectorDetected");
    detector->empty = dlsym(library, "SherpaOnnxVoiceActivityDetectorEmpty");
    detector->clear = dlsym(library, "SherpaOnnxVoiceActivityDetectorClear");
    detector->reset = dlsym(library, "SherpaOnnxVoiceActivityDetectorReset");
    if (!create || !detector->destroy || !detector->accept || !detector->detected ||
        !detector->empty || !detector->clear || !detector->reset) {
        MRVadDestroy(detector);
        return NULL;
    }

    SherpaOnnxVadModelConfig config = {0};
    config.silero_vad.model = model;
    config.silero_vad.threshold = threshold;
    config.silero_vad.min_silence_duration = 0.35f;
    config.silero_vad.min_speech_duration = 0.20f;
    config.silero_vad.window_size = 512;
    config.silero_vad.max_speech_duration = 15.0f;
    config.sample_rate = 16000;
    config.num_threads = 1;
    config.provider = "cpu";
    config.debug = 0;

    detector->vad = create(&config, 10.0f);
    if (!detector->vad) {
        MRVadDestroy(detector);
        return NULL;
    }
    return detector;
}

void MRVadDestroy(MRVadDetector *vad) {
    if (vad->vad) vad->destroy(vad->vad);
    dlclose(vad->library);
    free(vad);
}

int32_t MRVadProcess(MRVadDetector *vad, const float *samples, int32_t count) {
    if (!vad || !vad->vad || !samples || count <= 0) return vad ? vad->lastDetected : 0;
    int32_t offset = 0;
    int32_t anyDetected = 0;
    int32_t processedWindow = 0;
    while (offset < count) {
        int32_t space = 512 - vad->pendingCount;
        int32_t take = (count - offset) < space ? (count - offset) : space;
        memcpy(vad->pending + vad->pendingCount, samples + offset, (size_t)take * sizeof(float));
        vad->pendingCount += take;
        offset += take;
        if (vad->pendingCount == 512) {
            vad->accept(vad->vad, vad->pending, 512);
            vad->pendingCount = 0;
            processedWindow = 1;
            int32_t isSpeech = vad->detected(vad->vad) ? 1 : 0;
            vad->lastDetected = isSpeech;
            if (isSpeech) anyDetected = 1;
            if (!vad->empty(vad->vad)) {
                vad->clear(vad->vad);
            }
        }
    }
    return processedWindow ? anyDetected : vad->lastDetected;
}

void MRVadReset(MRVadDetector *vad) {
    if (!vad || !vad->vad) return;
    vad->pendingCount = 0;
    vad->lastDetected = 0;
    vad->reset(vad->vad);
}
