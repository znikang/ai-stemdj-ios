// SenseVoice-Small for word-timed lyrics (sensevoice.h, the same C++ as the Android
// apps), behind the plain C functions in StemDJBridge.h for Swift.
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <string>

#include "StemDJBridge.h"
#include "sensevoice.h"

namespace {
std::atomic<bool> gAbort{false};
std::atomic<int> gProgress{0};
}  // namespace

struct SDJSenseVoice {
    sv::Model model;
    SDJSenseVoice(const char* m, const char* t, int threads) : model(m, t, threads) {}
};

SDJSenseVoice* sdj_sv_create(const char* modelPath, const char* tokensPath, int threads) {
    try {
        return new SDJSenseVoice(modelPath, tokensPath, threads);
    } catch (const std::exception&) {
        return nullptr;
    }
}

void sdj_sv_free(SDJSenseVoice* s) { delete s; }

char* sdj_sv_transcribe(SDJSenseVoice* s, const float* pcm, int64_t n, const char* lang) {
    if (!s || !pcm || n <= 0) return nullptr;
    gAbort.store(false);
    gProgress.store(0);
    try {
        const std::string json = s->model.transcribe(pcm, static_cast<size_t>(n), lang ? lang : "", &gAbort, &gProgress);
        if (gAbort.load()) return nullptr;
        char* out = static_cast<char*>(std::malloc(json.size() + 1));
        if (out) std::memcpy(out, json.c_str(), json.size() + 1);
        return out;
    } catch (const std::exception&) {
        return nullptr;
    }
}

void sdj_sv_free_string(char* s) { std::free(s); }
void sdj_sv_cancel(void) { gAbort.store(true); }
int sdj_sv_progress(void) { return gProgress.load(); }
