// Plain C interface to the shared C++ core (StemEngine, BeatTracker, WAV I/O),
// so Swift can call it through the bridging header. Same functions the
// Android app exposes over JNI (app/src/main/cpp/jni_bridge.cpp).
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SDJEngine SDJEngine;

SDJEngine* sdj_create(double outputSampleRate);
void sdj_destroy(SDJEngine* e);
// Only while the audio unit is stopped.
void sdj_set_output_rate(SDJEngine* e, double outputSampleRate);

// Audio thread: fills non-interleaved stereo. Never blocks or allocates.
void sdj_render(SDJEngine* e, float* left, float* right, int frames);

// Loads up to 6 stem WAVs (drums, bass, other, vocals, guitar, piano) onto a
// deck. Returns NULL, or an error message valid until the next call.
const char* sdj_load_stems(SDJEngine* e, int deck, const char* const* paths, int count);
void sdj_collect_garbage(SDJEngine* e);

// Loading from audio decoded in Swift (stems are kept as MP3 / AAC): make a
// track of `stems` stems, hand each one over as float stereo (copied, so the
// Swift arrays can go right after), then put it on a deck. sdj_track_load takes
// the track (freed, also on error); sdj_track_free only for one not loaded.
typedef struct SDJTrack SDJTrack;
SDJTrack* sdj_track_new(int stems, double sampleRate);
void sdj_track_set(SDJTrack* t, int stem, const float* left, const float* right, int64_t frames);
const char* sdj_track_load(SDJEngine* e, int deck, SDJTrack* t);
void sdj_track_free(SDJTrack* t);

void sdj_set_playing(SDJEngine* e, int deck, bool playing);
void sdj_seek(SDJEngine* e, int deck, double seconds);
void sdj_set_rate(SDJEngine* e, int deck, float rate);
void sdj_set_keylock(SDJEngine* e, int deck, bool on);
void sdj_set_scratch(SDJEngine* e, int deck, bool on);
void sdj_set_scratch_velocity(SDJEngine* e, int deck, float v);
void sdj_set_bend(SDJEngine* e, int deck, float b);
void sdj_set_deck_gain(SDJEngine* e, int deck, float g);
void sdj_set_stem_mute(SDJEngine* e, int deck, int stem, bool muted);
void sdj_set_stem_solo(SDJEngine* e, int deck, int stem, bool solo);
void sdj_set_crossfader(SDJEngine* e, float x);
void sdj_set_master_gain(SDJEngine* e, float g);

// out[9] = position s, duration s, playing, peak, loaded, BPM now, SYNC factor,
//          loop start s, loop end s (-1 = no loop)
void sdj_deck_state(SDJEngine* e, int deck, float* out);

// Beats of a (drums) WAV. Writes up to `capacity` beat times; returns the count
// (0 = none). *bpm average tempo, *downbeat first beat of a bar.
int sdj_analyze_beats(const char* wavPath, double* beats, int capacity, double* bpm, int* downbeat);
// The same from decoded float stereo.
int sdj_analyze_beats_pcm(const float* left, const float* right, int64_t frames, double sampleRate,
                          double* beats, int capacity, double* bpm, int* downbeat);
void sdj_set_beat_grid(SDJEngine* e, int deck, const double* beats, int count, int downbeat);
void sdj_set_sync(SDJEngine* e, int deck, bool on);
// LOOP: `beats` beats from the beat nearest the playhead (resizes a playing loop). false without beats.
bool sdj_loop_beats(SDJEngine* e, int deck, double beats);
void sdj_set_loop(SDJEngine* e, int deck, double startSec, double endSec);
void sdj_clear_loop(SDJEngine* e, int deck);

// ---- on-device separation (htdemucs, 4 stems; same C++ as the Android app)

typedef struct SDJSeparator SDJSeparator;

// Loads the split htdemucs ONNX model (manifest .txt). useCoreML: Neural
// Engine / GPU where Core ML supports the graph, CPU elsewhere. Returns NULL on
// failure; *error then points to a message valid until the next load.
SDJSeparator* sdj_separator_load(const char* manifestPath, const char* cacheDir, bool useCoreML, const char** error);
void sdj_separator_free(SDJSeparator* s);
// Load report ("Core ML parts: 12/15" ...).
const char* sdj_separator_report(SDJSeparator* s);

// Separates 44.1 kHz planar stereo into outDir/{drums,bass,other,vocals}.wav.
// Blocking (run it on a background thread). Returns NULL or an error message.
const char* sdj_separate(SDJSeparator* s, const float* left, const float* right, long long frames, const char* outDir);
// From any thread while sdj_separate runs: 0..1, and stop.
float sdj_separator_progress(SDJSeparator* s);
void sdj_separator_cancel(SDJSeparator* s);

// SenseVoice-Small (SenseVoiceBridge.cpp): word-timed lyrics. model.int8.onnx +
// tokens.txt -> handle (NULL on failure).
typedef struct SDJSenseVoice SDJSenseVoice;
SDJSenseVoice* sdj_sv_create(const char* modelPath, const char* tokensPath, int threads);
void sdj_sv_free(SDJSenseVoice* s);
// 16 kHz mono in -1..1 -> UTF-8 JSON [{"text", "words": [{"w", "s", "e"}]}] (free it with
// sdj_sv_free_string), NULL on failure or when cancelled. lang: "zh", "ja", "en", "ko",
// "yue" or "" (detect). Slow: not on the main thread.
char* sdj_sv_transcribe(SDJSenseVoice* s, const float* pcm, int64_t n, const char* lang);
void sdj_sv_free_string(char* s);
// Stops a running sdj_sv_transcribe (it returns NULL).
void sdj_sv_cancel(void);
// How far the running transcription is, 0..100.
int sdj_sv_progress(void);

#ifdef __cplusplus
}
#endif
