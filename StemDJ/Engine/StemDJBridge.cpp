#include "StemDJBridge.h"

#include <algorithm>
#include <cmath>
#include <atomic>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <vector>

#include "Core/BeatTracker.h"
#include "Core/OnnxBackend.h"
#include "Core/Separator.h"
#include "Core/StemEngine.h"
#include "Core/WavIO.h"

using namespace stemdj;

struct SDJEngine {
    explicit SDJEngine(double sr) : engine(sr) {}
    StemEngine engine;
    std::mutex control;  // loads and garbage collection (not the audio thread)
    std::string lastError;
};

extern "C" {

SDJEngine* sdj_create(double sr) { return new (std::nothrow) SDJEngine(sr > 0 ? sr : 48000.0); }
void sdj_destroy(SDJEngine* e) { delete e; }
void sdj_set_output_rate(SDJEngine* e, double sr) { e->engine.setOutputSampleRate(sr); }

void sdj_render(SDJEngine* e, float* l, float* r, int frames) { e->engine.render(l, r, frames); }

const char* sdj_load_stems(SDJEngine* e, int deck, const char* const* paths, int count) {
    std::vector<std::string> p(paths, paths + std::max(0, count));
    std::string err;
    std::unique_ptr<TrackData> track;
    try {
        track = loadStemFiles(p.data(), static_cast<int>(p.size()), &err);
    } catch (const std::bad_alloc&) {
        err = "記憶體不足";
    }
    std::lock_guard<std::mutex> g(e->control);
    if (!track) {
        e->lastError = err.empty() ? "載入失敗" : err;
        return e->lastError.c_str();
    }
    e->engine.deck(deck).loadTrack(std::move(track));
    return nullptr;
}

struct SDJTrack {
    std::unique_ptr<TrackData> data;
    std::vector<int64_t> frames;
};

SDJTrack* sdj_track_new(int stems, double sampleRate) {
    auto* t = new (std::nothrow) SDJTrack();
    if (!t) return nullptr;
    t->data = std::make_unique<TrackData>();
    t->data->numStems = std::clamp(stems, 1, kMaxStems);
    t->data->sampleRate = sampleRate > 0 ? sampleRate : 44100.0;
    t->frames.assign(static_cast<size_t>(t->data->numStems), 0);
    return t;
}

void sdj_track_set(SDJTrack* t, int stem, const float* l, const float* r, int64_t frames) {
    if (!t || stem < 0 || stem >= t->data->numStems || !l || !r || frames <= 0) return;
    auto& pcm = t->data->pcm[static_cast<size_t>(stem)];
    try {
        pcm.resize(static_cast<size_t>(frames) * 2);
    } catch (const std::bad_alloc&) {
        return;  // stays empty: sdj_track_load reports it
    }
    auto q = [](float v) { return static_cast<int16_t>(std::lround(std::clamp(v, -1.0f, 1.0f) * 32767.0f)); };
    for (int64_t i = 0; i < frames; ++i) {
        pcm[static_cast<size_t>(2 * i)] = q(l[i]);
        pcm[static_cast<size_t>(2 * i + 1)] = q(r[i]);
    }
    t->frames[static_cast<size_t>(stem)] = frames;
}

const char* sdj_track_load(SDJEngine* e, int deck, SDJTrack* t) {
    std::unique_ptr<SDJTrack> own(t);
    std::lock_guard<std::mutex> g(e->control);
    if (!t) {
        e->lastError = "記憶體不足";
        return e->lastError.c_str();
    }
    int64_t length = -1;
    for (int64_t f : t->frames) length = length < 0 ? f : std::min(length, f);  // tolerate off-by-a-few
    if (length < 2) {
        e->lastError = "讀不到聲音";
        return e->lastError.c_str();
    }
    t->data->length = length;
    e->engine.deck(deck).loadTrack(std::move(t->data));
    return nullptr;
}

void sdj_track_free(SDJTrack* t) { delete t; }

void sdj_collect_garbage(SDJEngine* e) {
    std::lock_guard<std::mutex> g(e->control);
    e->engine.collectGarbage();
}

void sdj_set_playing(SDJEngine* e, int d, bool v) { e->engine.deck(d).setPlaying(v); }
void sdj_seek(SDJEngine* e, int d, double s) { e->engine.deck(d).seekSeconds(s); }
void sdj_set_rate(SDJEngine* e, int d, float r) { e->engine.deck(d).setRate(r); }
void sdj_set_keylock(SDJEngine* e, int d, bool on) { e->engine.deck(d).setKeylock(on); }
void sdj_set_scratch(SDJEngine* e, int d, bool on) { e->engine.deck(d).setScratch(on); }
void sdj_set_scratch_velocity(SDJEngine* e, int d, float v) { e->engine.deck(d).setScratchVelocity(v); }
void sdj_set_bend(SDJEngine* e, int d, float b) { e->engine.deck(d).setBend(b); }
void sdj_set_deck_gain(SDJEngine* e, int d, float g) { e->engine.deck(d).setGain(g); }
void sdj_set_stem_mute(SDJEngine* e, int d, int s, bool m) { e->engine.deck(d).setStemMute(s, m); }
void sdj_set_stem_solo(SDJEngine* e, int d, int s, bool v) { e->engine.deck(d).setStemSolo(s, v); }
void sdj_set_crossfader(SDJEngine* e, float x) { e->engine.setCrossfader(x); }
void sdj_set_master_gain(SDJEngine* e, float g) { e->engine.setMasterGain(g); }

void sdj_deck_state(SDJEngine* e, int d, float* out) {
    Deck& k = e->engine.deck(d);
    out[0] = static_cast<float>(k.positionSeconds());
    out[1] = static_cast<float>(k.durationSeconds());
    out[2] = k.isPlaying() ? 1.f : 0.f;
    out[3] = k.peak();
    out[4] = k.isLoaded() ? 1.f : 0.f;
    out[5] = k.currentBpm();
    out[6] = k.syncFactor();
    out[7] = static_cast<float>(k.loopStartSec());
    out[8] = static_cast<float>(k.loopEndSec());
}

int sdj_analyze_beats(const char* path, double* beats, int capacity, double* bpm, int* downbeat) {
    AudioBuffer buf;
    if (!path || !readWav(path, buf) || buf.channels.empty()) return 0;
    const int64_t n = buf.frames();
    std::vector<float> mono(static_cast<size_t>(n), 0.f);
    const float g = 1.0f / static_cast<float>(buf.channels.size());
    for (const auto& ch : buf.channels)
        for (int64_t i = 0; i < n; ++i) mono[i] += g * ch[i];
    buf.channels.clear();
    const BeatInfo r = trackBeats(mono.data(), n, buf.sampleRate);
    if (bpm) *bpm = r.bpm;
    if (downbeat) *downbeat = r.downbeat;
    const int count = static_cast<int>(r.beats.size());
    if (beats && capacity > 0) std::copy_n(r.beats.begin(), std::min(count, capacity), beats);
    return count;
}

int sdj_analyze_beats_pcm(const float* l, const float* r, int64_t frames, double sampleRate,
                          double* beats, int capacity, double* bpm, int* downbeat) {
    if (!l || !r || frames <= 0) return 0;
    std::vector<float> mono(static_cast<size_t>(frames));
    for (int64_t i = 0; i < frames; ++i) mono[static_cast<size_t>(i)] = 0.5f * (l[i] + r[i]);
    const BeatInfo b = trackBeats(mono.data(), frames, sampleRate);
    if (bpm) *bpm = b.bpm;
    if (downbeat) *downbeat = b.downbeat;
    const int count = static_cast<int>(b.beats.size());
    if (beats && capacity > 0) std::copy_n(b.beats.begin(), std::min(count, capacity), beats);
    return count;
}

void sdj_set_beat_grid(SDJEngine* e, int d, const double* beats, int count, int downbeat) {
    e->engine.deck(d).setBeatGrid(std::vector<double>(beats, beats + std::max(0, count)), downbeat);
}

void sdj_set_sync(SDJEngine* e, int d, bool on) { e->engine.deck(d).setSync(on); }
bool sdj_loop_beats(SDJEngine* e, int d, double beats) { return e->engine.deck(d).loopBeats(beats); }
void sdj_set_loop(SDJEngine* e, int d, double s, double en) { e->engine.deck(d).setLoop(s, en); }
void sdj_clear_loop(SDJEngine* e, int d) { e->engine.deck(d).clearLoop(); }

}  // extern "C"

struct SDJSeparator {
    OnnxBackend backend;
    std::string report;
    std::string error;
    std::atomic<float> progress{0.f};
    std::atomic<bool> cancel{false};
};

namespace {
std::string g_loadError;
}

extern "C" {

SDJSeparator* sdj_separator_load(const char* manifest, const char* cacheDir, bool useCoreML, const char** error) {
    auto s = std::make_unique<SDJSeparator>();
    OnnxOptions o;
    o.intraOpThreads = 4;
    o.lowMemory = true;
    o.useCoreML = useCoreML;
    o.cacheDir = cacheDir ? cacheDir : "";
    std::string err;
    if (!s->backend.load(manifest ? manifest : "", o, &err)) {
        g_loadError = err.empty() ? "模型載入失敗" : err;
        if (error) *error = g_loadError.c_str();
        return nullptr;
    }
    s->report = s->backend.diagnostics();
    return s.release();
}

void sdj_separator_free(SDJSeparator* s) { delete s; }
const char* sdj_separator_report(SDJSeparator* s) { return s->report.c_str(); }
float sdj_separator_progress(SDJSeparator* s) { return s->progress.load(); }
void sdj_separator_cancel(SDJSeparator* s) { s->cancel.store(true); }

const char* sdj_separate(SDJSeparator* s, const float* left, const float* right, long long frames, const char* outDir) {
    s->cancel.store(false);
    s->progress.store(0.f);
    SeparateOptions opt;
    opt.threads = 1;          // one window at a time: ORT / Core ML parallelise inside
    opt.chunkSeconds = 30.0;  // smaller windows: less memory (iOS kills apps above ~3.3 GB)
    opt.minChunkSeconds = 20.0;
    std::unique_ptr<TrackData> t;
    try {
        t = separate(s->backend, left, right, frames, opt, [s](float p) { s->progress.store(p); }, &s->cancel);
    } catch (const Cancelled&) {
        s->error = "已取消";
        return s->error.c_str();
    } catch (const std::bad_alloc&) {
        s->error = "記憶體不足";
        return s->error.c_str();
    } catch (const std::exception& e) {
        s->error = e.what();
        return s->error.c_str();
    }
    if (!t) {
        s->error = "分軌失敗";
        return s->error.c_str();
    }
    for (int i = 0; i < t->numStems; ++i) {
        const std::string path = std::string(outDir) + "/" + kStemNames[i] + ".wav";
        std::string err;
        if (!writeWav16Stereo(path, t->pcm[i].data(), t->length, static_cast<int>(t->sampleRate), &err)) {
            s->error = "存不了分軌：" + err;
            return s->error.c_str();
        }
    }
    s->progress.store(1.f);
    return nullptr;
}

}  // extern "C"
