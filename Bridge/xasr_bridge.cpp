// Streaming Chinese/English recognition with X-ASR (Zipformer transducer) on
// sherpa-onnx. Speaks the same stdin/stdout protocol as asr_bridge.cpp:
// mono f32le 16 kHz in, one JSON event per line out.
#include <sherpa-onnx/c-api/c-api.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <unistd.h>

static std::string quote(const std::string& s) {
    std::string o = "\"";
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') { o += '\\'; o += (char)c; }
        else if (c < 32) { char b[8]; snprintf(b, sizeof b, "\\u%04x", c); o += b; }
        else o += (char)c;
    }
    return o + '"';
}

static std::vector<char32_t> decode(const std::string& s) {
    std::vector<char32_t> out;
    for (size_t i = 0; i < s.size();) {
        unsigned char c = s[i];
        int n = c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : (c >> 3) == 30 ? 4 : 1;
        char32_t cp = n == 1 ? c : n == 2 ? (c & 0x1f) : n == 3 ? (c & 0x0f) : (c & 0x07);
        for (int k = 1; k < n && i + k < s.size(); ++k) cp = (cp << 6) | (s[i + k] & 0x3f);
        out.push_back(cp); i += n;
    }
    return out;
}

static void append(std::string& o, char32_t cp) {
    if (cp < 0x80) o += (char)cp;
    else if (cp < 0x800) { o += (char)(0xc0 | (cp >> 6)); o += (char)(0x80 | (cp & 0x3f)); }
    else if (cp < 0x10000) { o += (char)(0xe0 | (cp >> 12)); o += (char)(0x80 | ((cp >> 6) & 0x3f)); o += (char)(0x80 | (cp & 0x3f)); }
    else { o += (char)(0xf0 | (cp >> 18)); o += (char)(0x80 | ((cp >> 12) & 0x3f)); o += (char)(0x80 | ((cp >> 6) & 0x3f)); o += (char)(0x80 | (cp & 0x3f)); }
}

static bool han(char32_t c) { return (c >= 0x3400 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0x9fff) || (c >= 0xf900 && c <= 0xfaff); }
static bool cjkPunct(char32_t c) {
    static const std::u32string marks = U"，。！？；：、（）《》〈〉【】「」『』“”‘’";
    return marks.find(c) != std::u32string::npos;
}
static bool opening(char32_t c) {
    static const std::u32string marks = U"（《〈【「『“‘";
    return marks.find(c) != std::u32string::npos;
}
static bool tightBefore(char32_t c) {
    return c == ',' || c == '.' || c == '!' || c == '?' || c == ';' || c == ':' || c == '%' || c == ')' || c == ']' || c == '}'
        || (cjkPunct(c) && !opening(c));
}

/// sherpa-onnx renders BPE pieces with spaces ("我 们 用 Python ，"). Remove the
/// spaces Chinese typography never has, the same rules as the model's reference
/// wrapper (sherpa_streaming_infer.py), and collapse runs of whitespace.
static std::string normalize(const std::string& raw) {
    std::vector<char32_t> in = decode(raw), out;
    for (size_t i = 0; i < in.size(); ++i) {
        char32_t c = in[i];
        if (c == ' ' || c == '\t' || c == '\n') {
            size_t j = i; while (j < in.size() && (in[j] == ' ' || in[j] == '\t' || in[j] == '\n')) ++j;
            if (out.empty() || j == in.size()) { i = j - 1; continue; }
            char32_t a = out.back(), b = in[j];
            bool drop = ((han(a) || cjkPunct(a)) && (han(b) || cjkPunct(b))) || tightBefore(b) || opening(a);
            if (!drop) out.push_back(' ');
            i = j - 1; continue;
        }
        out.push_back(c);
    }
    std::string o; for (char32_t c : out) append(o, c);
    return o;
}

static unsigned long long utterance = 0;
static long long samples = 0;
static std::string last;
static bool emitted = false;

static void emit(const char* type, const std::string& text) {
    printf("{\"type\":\"%s\",\"utterance\":%llu,\"text\":%s,\"audio\":%.3f}\n",
           type, utterance, quote(text).c_str(), samples / 16000.0);
    fflush(stdout);
}

static std::string current(const SherpaOnnxOnlineRecognizer* rec, const SherpaOnnxOnlineStream* stream) {
    const SherpaOnnxOnlineRecognizerResult* r = SherpaOnnxGetOnlineStreamResult(rec, stream);
    std::string text = r && r->text ? normalize(r->text) : "";
    SherpaOnnxDestroyOnlineRecognizerResult(r);
    return text;
}

/// X-ASR predicts a mark from the speech that follows it, so a sentence ended by
/// silence arrives bare ("有没有问题"). The endpoint is >= 2 s of silence, which is
/// a sentence end: close it, or the segmenter joins it to the next utterance.
static std::string terminate(const std::string& text) {
    std::vector<char32_t> cps = decode(text);
    if (cps.empty()) return text;
    char32_t c = cps.back();
    std::string out = text;
    if (han(c)) out += "。";
    else if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) out += ".";
    return out;
}

static void closeUtterance(const SherpaOnnxOnlineRecognizer* rec, const SherpaOnnxOnlineStream* stream, bool endpoint) {
    std::string text = endpoint ? terminate(current(rec, stream)) : current(rec, stream);
    // A silent stretch is not an utterance; only close what was shown.
    if (!text.empty() || emitted) { emit("final", text); ++utterance; }
    last.clear(); emitted = false;
}

static void drain(const SherpaOnnxOnlineRecognizer* rec, const SherpaOnnxOnlineStream* stream) {
    bool decoded = false;
    while (SherpaOnnxIsOnlineStreamReady(rec, stream)) { SherpaOnnxDecodeOnlineStream(rec, stream); decoded = true; }
    if (!decoded) return;
    if (SherpaOnnxOnlineStreamIsEndpoint(rec, stream)) {
        closeUtterance(rec, stream, true);
        SherpaOnnxOnlineStreamReset(rec, stream);
        return;
    }
    // Report every decode step, even unchanged: Swift needs hypotheses with
    // advancing audio to establish prefix stability.
    std::string text = current(rec, stream);
    if (text.empty() && last.empty()) return;
    emit("partial", text); last = text; emitted = true;
}

int main(int argc, char** argv) {
    if (argc != 5) { fprintf(stderr, "Usage: xasr-bridge ENCODER DECODER JOINER TOKENS < mono-f32le-16000\n"); return 1; }
    SherpaOnnxOnlineRecognizerConfig config;
    memset(&config, 0, sizeof config);
    config.feat_config.sample_rate = 16000;
    config.feat_config.feature_dim = 80;
    config.model_config.transducer.encoder = argv[1];
    config.model_config.transducer.decoder = argv[2];
    config.model_config.transducer.joiner = argv[3];
    config.model_config.tokens = argv[4];
    config.model_config.provider = "cpu";
    config.model_config.num_threads = 2;
    config.model_config.model_type = "zipformer2";
    config.decoding_method = "greedy_search";
    config.max_active_paths = 4;
    // Same 2 s end-of-utterance window as the Nemotron bridge: shorter windows
    // close utterances at hesitation pauses and reset the decoder mid-sentence.
    config.enable_endpoint = 1;
    config.rule1_min_trailing_silence = 2.4f;
    config.rule2_min_trailing_silence = 2.0f;
    // Rule 3 closes an utterance at a fixed length, mid-word if need be. At 30 s it cut one in
    // seven meeting sentences; keep it only as a backstop for speech without a single pause.
    config.rule3_min_utterance_length = 600.0f;
    const SherpaOnnxOnlineRecognizer* rec = SherpaOnnxCreateOnlineRecognizer(&config);
    if (!rec) { fprintf(stderr, "ASR: failed to create X-ASR recognizer\n"); return 2; }
    const SherpaOnnxOnlineStream* stream = SherpaOnnxCreateOnlineStream(rec);
    puts("{\"type\":\"ready\"}"); fflush(stdout);
    float frame[320]; size_t filled = 0;
    for (;;) {
        ssize_t n = read(STDIN_FILENO, ((char*)frame) + filled, sizeof frame - filled);
        if (n <= 0) break;
        filled += (size_t)n;
        if (filled == sizeof frame) {
            SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, frame, 320);
            samples += 320; filled = 0;
            drain(rec, stream);
        }
    }
    if (filled >= 4) { SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, frame, (int32_t)(filled / 4)); samples += filled / 4; }
    // Trailing silence lets the last chunk's right context reach the decoder.
    static float silence[16000 * 16 / 10] = {0};
    SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, silence, (int32_t)(sizeof silence / sizeof *silence));
    SherpaOnnxOnlineStreamInputFinished(stream);
    while (SherpaOnnxIsOnlineStreamReady(rec, stream)) SherpaOnnxDecodeOnlineStream(rec, stream);
    closeUtterance(rec, stream, false);
    SherpaOnnxDestroyOnlineStream(stream);
    SherpaOnnxDestroyOnlineRecognizer(rec);
    return 0;
}
