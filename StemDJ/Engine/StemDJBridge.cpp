#include "StemDJBridge.h"

#include <algorithm>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <vector>

#include "Core/BeatTracker.h"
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

void sdj_set_beat_grid(SDJEngine* e, int d, const double* beats, int count, int downbeat) {
    e->engine.deck(d).setBeatGrid(std::vector<double>(beats, beats + std::max(0, count)), downbeat);
}

void sdj_set_sync(SDJEngine* e, int d, bool on) { e->engine.deck(d).setSync(on); }

}  // extern "C"
