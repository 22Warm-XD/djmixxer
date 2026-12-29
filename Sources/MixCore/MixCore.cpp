#include "MixCore.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <utility>
#include <vector>

#include <sys/mman.h>
#include <unistd.h>

namespace {

// Память под песни берём у системы напрямую. Обычный free придерживает большие куски про запас:
// песен уже нет, а программа занимает больше гигабайта. Так она возвращается сразу. Память приходит обнулённой.
const size_t kPage = size_t(getpagesize());
void *grab(size_t bytes) {
    size_t all = (bytes + kPage * 2 - 1) / kPage * kPage;   // первая страница хранит размер
    void *m = mmap(nullptr, all, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (m == MAP_FAILED) std::abort();
    *static_cast<size_t *>(m) = all;
    return static_cast<char *>(m) + kPage;
}
void drop(void *p) {
    if (!p) return;
    void *m = static_cast<char *>(p) - kPage;
    munmap(m, *static_cast<size_t *>(m));
}

constexpr int kHop = 1024;      // длина зерна растяжения
constexpr int kSearch = 480;    // насколько зерно может сдвинуться, чтобы совпасть по волне
constexpr int kFar = 704;       // и насколько, если посреди него удар
constexpr int kStep = 32;       // шаг, с которым ищем начала ударов
constexpr float kPull = 0.8f;    // как сильно держимся своего места: от этого бит идёт ровнее
constexpr float kBreak = 0.5f;   // цена прыжка посреди удара
constexpr float kLate = 0.4f;    // цена удара не на своём месте
/// Как внутри зерна нарастает новый кусок.
struct Rise { float w[kHop / kStep]; Rise() { for (int b = 0; b < kHop / kStep; b++) w[b] = 0.5f - 0.5f * std::cos(float(M_PI) * (b + 0.5f) * kStep / kHop); } };
const Rise kRise;
constexpr int kSub = 32;        // шаг автоматизации
constexpr int kEchoSize = 1 << 17;
constexpr int kLookahead = 64;

const float kDefaults[DJ_PARAM_COUNT] = {1, 1, 1, 1, 0, 0, 1, 1, 1, 1, 1};

struct Biquad {
    float b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
    float z1[2] = {}, z2[2] = {};
    inline float run(int ch, float x) {
        float y = b0 * x + z1[ch];
        z1[ch] = b1 * x - a1 * y + z2[ch];
        z2[ch] = b2 * x - a2 * y;
        return y;
    }
    enum Kind { Low, High, All };
    void set(Kind kind, double f, double sr) {
        double w = 2 * M_PI * f / sr, c = std::cos(w), al = std::sin(w) / (2 * M_SQRT1_2), a0 = 1 + al;
        if (kind == Low) { b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = b0; }
        if (kind == High) { b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = b0; }
        if (kind == All) { b0 = (1 - al) / a0; b1 = -2 * c / a0; b2 = 1; }
        a1 = -2 * c / a0;
        a2 = (1 - al) / a0;
    }
};

struct Svf {
    float s1[2] = {}, s2[2] = {};
    float g = 0, k = 1, d = 1;
    void set(double f, double sr) {
        g = std::tan(M_PI * std::min(f, sr * 0.45) / sr);
        k = 0.85f;
        d = 1 / (1 + g * (g + k));
    }
    inline void run(int ch, float x, float &lp, float &hp) {
        hp = (x - (g + k) * s1[ch] - s2[ch]) * d;
        float bp = g * hp + s1[ch];
        s1[ch] = g * hp + bp;
        lp = g * bp + s2[ch];
        s2[ch] = g * bp + lp;
    }
};

struct Deck {
    float *buf = nullptr;
    int16_t *voice = nullptr;   // голос отдельно, той же длины, что и buf
    float beatGain = 1, voiceGain = 0; // звук = песня * beatGain + голос * voiceGain
    bool split = false;
    int64_t frames = 0;
    float trim = 1;
    bool playing = false, ended = false;
    float gate = 0;

    // Растяжение (WSOLA): каждое зерно плавно сменяет естественное продолжение предыдущего.
    int64_t oldP = -1, newP = 0;
    int idx = 0, fade = kHop;
    double nominal = 0;
    float body = 0;             // обычная громкость верха, от неё считаем удары

    bool looping = false;
    double loopIn = 0, loopOut = 0;

    // Пластинка
    double frac = 0;
    float hL[4] = {}, hR[4] = {};
    bool primed = false;

    float target[DJ_PARAM_COUNT], cur[DJ_PARAM_COUNT];
    bool cue = false;
    double glideT = 0, glideLen = 0; // темп возвращается к 1 по мягкой дуге: сколько прошло и сколько всего, секунды. 0 = стоит на месте
    float glideFrom = 1;
    bool resetWhenSilent = false;

    Biquad lp1[2], hp1[2], lp2[2], hp2[2], ap;
    Svf svf;
    std::vector<float> echo;
    int echoPos = 0, echoLen = 16000;
    float echoLp[2] = {}, echoHp[2] = {};
    float bass = 0, level = 0;

    // Для интерфейса
    std::atomic<double> pubPos{0};
    std::atomic<int64_t> pubFrames{0};
    std::atomic<float> pub[DJ_PARAM_COUNT], pubLevel{0}, pubBass{0};
    std::atomic<bool> pubPlaying{false}, pubLoop{false}, pubEnded{false};

    Deck() : echo(kEchoSize * 2, 0.f) {
        for (int i = 0; i < DJ_PARAM_COUNT; i++) { target[i] = cur[i] = kDefaults[i]; pub[i] = kDefaults[i]; }
    }

    inline float at(int ch, int64_t i) const {
        if (i < 0 || i >= frames) return 0.f;
        const float s = buf[ch * frames + i];
        return split ? s * beatGain + voice[ch * frames + i] * voiceGain : s;
    }
    // Музыка без голоса это песня минус голос, поэтому обе ручки сводятся к двум множителям.
    void stems() {
        split = voice && (std::fabs(cur[DJ_VOICE] - 1) > 1e-3f || std::fabs(cur[DJ_BEAT] - 1) > 1e-3f);
        beatGain = cur[DJ_BEAT];
        voiceGain = (cur[DJ_VOICE] - cur[DJ_BEAT]) * (1.f / 32767.f);
    }
    double position() const { return double(newP + idx); }

    void jump(double pos, int fadeLen, bool fromSilence) {
        oldP = fromSilence ? -1 : newP + idx;
        newP = (int64_t)std::llround(pos);
        nominal = double(newP);
        idx = 0;
        fade = fadeLen;
        ended = false;
    }

    // Лучшее место для следующего зерна рядом с center: где волна похожа на продолжение.
    // Зерно охотнее всего идёт за естественным продолжением, поэтому ускоренный трек копит опоздание, а замедленный спешит,
    // пока не упрётся в край окна. `lean` (-1...1) велит прыгать с упреждением: сдвиг ходит вокруг нуля, и два трека бьют вместе.
    // Прыжок посреди удара слышно: удар двоится и бит дрожит. Поэтому прыгаем между ударами, а сам удар идёт нетронутым и вовремя.
    int64_t search(int64_t center, int64_t ref, double lean) {
        constexpr int kLead = kStep * 14;   // столько звука нужно до зерна, чтобы увидеть начало удара
        if (ref - kLead < 0 || ref + kHop >= frames || center - kFar - kLead < 0 || center + kFar + kHop >= frames) return center;
        // Когда звучит один голос или один бит, волну сравниваем именно у него, иначе голос дрожит.
        float ownAll[kLead + kHop], nearAll[kLead + kHop + kFar * 2 + 16];
        const int64_t base = center - kFar - 6;
        const float *l = buf, *r = buf + frames;
        for (int i = 0; i < kLead + kHop; i++) { int64_t j = ref - kLead + i; ownAll[i] = split ? at(0, j) + at(1, j) : l[j] + r[j]; }
        for (int i = 0; i < int(std::size(nearAll)); i++) { int64_t j = base - kLead + i; nearAll[i] = split || j < 0 || j >= frames ? at(0, j) + at(1, j) : l[j] + r[j]; }
        const float *own = ownAll + kLead, *near = nearAll + kLead;

        // Где начинаются удары: резкий рост верха и середины против того, что было на сотую секунды раньше.
        constexpr int kOwn = kHop / kStep, kNear = (kHop + kFar * 2 + 16) / kStep;
        float hitOwn[kOwn], hitNear[kNear];
        float loud = 0;
        auto attacks = [&](const float *x, float *out, int n, float *mean) {
            float e[kNear + 14];
            for (int b = 0; b < n + 14; b++) {
                float q = 0;
                for (int i = std::max(1, b * kStep); i < (b + 1) * kStep; i++) { float d = x[i] - x[i - 1]; q += d * d; }
                e[b] = std::sqrt(q);
            }
            if (mean) { for (int b = 14; b < n + 14; b++) *mean += e[b] / n; body = body > 0 ? body + (*mean - body) * 0.06f : *mean; }
            float before = 0;
            for (int b = 1; b < 12; b++) before += e[b];
            for (int b = 14; b < n + 14; b++) {
                before += e[b - 2] - e[b - 13];
                float up = e[b] / (before / 11 + body * 0.2f + 1e-9f);
                out[b - 14] = std::clamp((up - 1.8f) / 1.6f, 0.f, 1.f) * std::clamp(e[b] / (body + 1e-9f) - 0.6f, 0.f, 1.f);
            }
        };
        attacks(ownAll, hitOwn, kOwn, &loud);
        attacks(nearAll, hitNear, kNear, nullptr);
        float gone = 0, any = 0;            // во что обойдётся бросить удар, который уже начался
        for (int b = 0; b < kOwn; b++) { gone = std::max(gone, hitOwn[b] * kRise.w[b]); any = std::max(any, hitOwn[b]); }

        float xx = 1e-9f;
        for (int i = 0; i < kHop; i += 2) xx += own[i] * own[i];
        auto wave = [&](int64_t c, int step) {
            float xy = 0, yy = 1e-9f;
            const float *b = near + (c - base);
            for (int i = 0; i < kHop; i += step) { xy += own[i] * b[i]; yy += b[i] * b[i]; }
            return xy / std::sqrt(yy * xx * 2 / step);
        };
        const int aim = int(lean * kSearch * 0.5), cut = int(std::abs(lean) * kSearch * 0.3);
        auto cost = [&](int64_t c) {
            int k = int(c - center), first = int(c - base) / kStep;
            float broken = 0, soon = 0;
            for (int b = 0; b < kOwn; b++) { float h = hitNear[first + b]; broken = std::max(broken, h * (1 - kRise.w[b])); soon = std::max(soon, h); }
            return kPull * std::abs(k - aim) / kSearch + kBreak * (gone + broken) + kLate * soon * std::abs(k) / kSearch;
        };
        int64_t best = center;
        float bestS = -1e30f;
        for (int k = -kSearch + (lean > 0 ? cut : 0); k <= kSearch - (lean < 0 ? cut : 0); k += 6) {
            float s = wave(center + k, 6) - cost(center + k);
            if (s > bestS) { bestS = s; best = center + k; }
        }
        bestS = -1e30f;
        int64_t coarse = best;
        for (int k = -5; k <= 5; k++) {
            float s = wave(coarse + k, 2);
            if (s > bestS) { bestS = s; best = coarse + k; }
        }
        // Само продолжение: волна совпадает целиком, и бросать нечего. Ради удара его можно вести чуть дальше обычного края.
        const int k = int(ref - center), edge = any > 0.25f ? kFar : kSearch;
        if (std::abs(k) <= edge && (std::abs(k) <= kSearch - (lean * k < 0 ? cut : 0) || any > 0.25f)
            && 1 - kPull * std::abs(k - aim) / kSearch - kLate * any * std::abs(k) / kSearch > bestS - cost(best)) return ref;
        return best;
    }

    void nextGrain() {
        int64_t natural = newP + kHop;
        // Сдвиг по нотам: читаем песню в p раз быстрее, а растягиваем в p раз сильнее. Темп остаётся тем же.
        double rate = cur[DJ_TEMPO] / std::clamp(cur[DJ_KEY], 0.5f, 2.f);
        bool unity = std::fabs(rate - 1) < 1e-4;
        nominal = unity ? double(natural) : nominal + kHop * rate;
        if (looping && loopOut > loopIn && nominal >= loopOut) nominal -= loopOut - loopIn;
        int64_t center = (int64_t)std::llround(nominal);
        oldP = natural;
        newP = unity ? center : search(center, natural, std::clamp((rate - 1) / 0.01, -1.0, 1.0));
        idx = 0;
        fade = kHop;
    }

    inline void pull(float &l, float &r) {
        if (idx >= kHop) nextGrain();
        int64_t n = newP + idx;
        if (idx < fade) {
            float w = 0.5f - 0.5f * std::cos(float(M_PI) * (idx + 0.5f) / fade);
            float ol = oldP < 0 ? 0 : at(0, oldP + idx), orr = oldP < 0 ? 0 : at(1, oldP + idx);
            l = ol + (at(0, n) - ol) * w;
            r = orr + (at(1, n) - orr) * w;
        } else {
            l = at(0, n);
            r = at(1, n);
        }
        idx++;
    }

    inline void sample(float &l, float &r, double v) {
        const bool even = v > 0.9999 && v < 1.0001;
        if (even && frac == 0 && !primed) { pull(l, r); return; }
        if (!primed) {
            for (int i = 0; i < 4; i++) pull(hL[i], hR[i]);
            primed = true;
        }
        // Вернулись к обычной скорости между двумя отсчётами: незаметно доползаем до ближайшего, и дальше звук снова точный.
        if (even && frac > 0) frac = frac > 0.999 ? 2 : frac + 1.001; else frac += v;
        while (frac >= 1) {
            for (int i = 0; i < 3; i++) { hL[i] = hL[i + 1]; hR[i] = hR[i + 1]; }
            pull(hL[3], hR[3]);
            frac -= 1;
        }
        auto cubic = [](const float *h, float t) {
            float a = 0.5f * (3 * (h[1] - h[2]) + h[3] - h[0]);
            float b = h[0] - 2.5f * h[1] + 2 * h[2] - 0.5f * h[3];
            float c = 0.5f * (h[2] - h[0]);
            return ((a * t + b) * t + c) * t + h[1];
        };
        l = cubic(hL, frac);
        r = cubic(hR, frac);
    }
};

// Простая драм-машина: бочка, хлопок, хэт, дробь, нарастание и тарелка. Всё синтезируется.
struct Drums {
    double sr = 44100, beat = 0;
    int step = -1;
    bool on = false;
    dj_drums p{};
    uint32_t seed = 22222;
    double kickT = 9, clapT = 9, hatT = 9, snareT = 9, crashT = 9, phase = 0, tone = 0;
    float hatDecay = 60, snareGain = 0;
    Svf hp, clapF, sweep, air;

    void init(double rate) { sr = rate; hp.set(7000, sr); clapF.set(1300, sr); air.set(4500, sr); sweep.set(400, sr); }
    void start(const dj_drums &d) { p = d; beat = 0; step = -1; on = d.beats > 0; }
    float noise() { seed = seed * 1664525u + 1013904223u; return float(int32_t(seed)) * (1.f / 2147483648.f); }

    void trigger(int s) {
        int total = p.beats * 4, left = total - s;
        if (p.kick > 0) {
            if (s % 4 == 0) { kickT = 0; phase = 0; }
            if (s % 8 == 4) clapT = 0;
            if (s % 4 == 2) { hatT = 0; hatDecay = 22; } else if (s % 2 == 1) { hatT = 0; hatDecay = 90; }
        }
        // Дробь перед вступлением: сначала восьмые, потом шестнадцатые.
        if (p.rise > 0 && p.kick > 0 && left <= 32 && (left <= 16 || s % 2 == 0)) {
            snareT = 0;
            tone = 0;
            snareGain = 0.10f + 0.24f * (1 - left / 32.f);
        }
    }

    // t: секунды от начала перехода.
    void run(double t, float &l, float &r) {
        const double dt = 1 / sr;
        if (on && t >= p.start) {
            double k = p.rampTo > p.rampFrom ? std::clamp((t - p.rampFrom) / (p.rampTo - p.rampFrom), 0.0, 1.0) : 0;
            int s = int(beat * 4 + 1e-6);
            if (beat >= p.beats - 1e-6) { on = false; if (p.rise > 0) crashT = 0; }
            else if (s != step) { step = s; trigger(s); }
            beat += (p.bpmFrom + (p.bpmTo - p.bpmFrom) * k) / 60 * dt;
        }
        float m = 0, side = 0, lp, h;
        if (kickT < 0.45) {
            phase += (47 + 130 * std::exp(-kickT * 34)) * dt;
            m += p.kick * 0.85f * float(std::sin(2 * M_PI * phase) * std::exp(-kickT * 8) * std::min(1.0, kickT * 900));
            m += p.kick * 0.10f * noise() * float(std::exp(-kickT * 350));
            kickT += dt;
        }
        if (clapT < 0.3) {
            double e = clapT < 0.024 ? std::exp(-std::fmod(clapT, 0.012) * 180) : std::exp(-(clapT - 0.024) * 22);
            clapF.run(0, noise() * float(e), lp, h);
            m += p.kick * 0.26f * h;
            clapT += dt;
        }
        if (hatT < 0.2) {
            hp.run(0, noise() * float(std::exp(-hatT * hatDecay)), lp, h);
            side += p.kick * 0.13f * h;
            hatT += dt;
        }
        if (snareT < 0.2) {
            tone += 195 * dt;
            m += p.rise * snareGain * float((noise() * 0.8 + 0.5 * std::sin(2 * M_PI * tone)) * std::exp(-snareT * 26));
            snareT += dt;
        }
        double up = on && t >= p.start ? 1 - (p.beats - beat) / std::min(8, std::max(1, p.beats)) : 0;
        if (up > 0 && p.rise > 0) {
            if ((int64_t(t * sr) & 31) == 0) sweep.set(350 * std::pow(18.0, up), sr);
            sweep.run(0, noise(), lp, h);
            side += p.rise * 0.11f * h * float(up * up);
        }
        if (crashT < 2.2) {
            air.run(0, noise(), lp, h);
            side += p.rise * 0.20f * h * float(std::exp(-crashT * 2.3));
            crashT += dt;
        }
        l += m + side;
        r += m + side * 0.8f;
    }
};

struct Command {
    enum Type { Load, Voice, Hush, Patch, Play, Seek, Loop, Set, EchoTime, Cue, Master, Split, Arm, Disarm } type;
    int deck = 0, param = 0;
    bool on = false;
    double a = 0, b = 0;
    float *buf = nullptr;
    int16_t *voice = nullptr;
    int64_t frames = 0;
    dj_transition *tr = nullptr;
};

} // namespace

struct dj_core {
    double sr;
    Deck decks[DJ_DECKS];

    static constexpr uint32_t kRing = 1024;
    Command ring[kRing];
    std::atomic<uint32_t> head{0}, tail{0};
    std::vector<std::pair<uint32_t, void *>> garbage; // освобождаем, когда звуковой поток уже отпустил
    float *owned[DJ_DECKS] = {};
    int16_t *ownedVoice[DJ_DECKS] = {};
    int64_t ownedFrames[DJ_DECKS] = {}, ownedVoiceFrames[DJ_DECKS] = {};
    std::atomic<int> readers{0}; // сколько потоков сейчас читают песни: пока читают, ничего не освобождаем

    dj_transition tr{};
    bool laneOff[DJ_MAX_LANES] = {};
    int phase = 0;
    int64_t elapsed = 0;
    Drums drums;
    bool toStarted = false;
    bool leading = false;       // уходящий уже подъезжает к общему темпу
    double leadAt = 0;
    float leadFrom = 1;
    int hit = 0;                // какой повтор слова следующий

    float master = 1, masterCur = 1;
    bool split = false;
    float delay[4][kLookahead] = {};
    int delayPos = 0;
    float limGain = 1, level = 0;

    std::atomic<int> pubPhase{0}, pubFrom{0}, pubTo{1};
    std::atomic<double> pubElapsed{0};
    std::atomic<uint32_t> pubFinished{0};
    std::atomic<float> pubLevel{0}, pubLim{1};

    explicit dj_core(double rate) : sr(rate) {
        drums.init(rate);
        for (auto &d : decks) {
            for (int i = 0; i < 2; i++) {
                d.lp1[i].set(Biquad::Low, 220, sr);
                d.hp1[i].set(Biquad::High, 220, sr);
                d.lp2[i].set(Biquad::Low, 2800, sr);
                d.hp2[i].set(Biquad::High, 2800, sr);
            }
            d.ap.set(Biquad::All, 2800, sr);
        }
    }

    void push(Command c, void *retire = nullptr) {
        uint32_t h = head.load(std::memory_order_relaxed);
        if (h - tail.load(std::memory_order_acquire) >= kRing) {
            // Звук не идёт, очередь никто не читает. Не теряем память.
            if (c.tr) drop(c.tr);
            return;
        }
        ring[h % kRing] = c;
        head.store(h + 1, std::memory_order_release);
        if (retire) garbage.push_back({h + 1, retire});
        if (readers.load(std::memory_order_acquire) > 0) return;
        uint32_t done = tail.load(std::memory_order_acquire);
        std::erase_if(garbage, [&](auto &g) {
            if (int32_t(done - g.first) < 0) return false;
            drop(g.second);
            return true;
        });
    }

    void apply(const Command &c) {
        Deck &d = decks[c.deck];
        switch (c.type) {
        case Command::Load:
            d.buf = c.buf;
            d.voice = nullptr;
            d.split = false;
            d.frames = c.frames;
            d.trim = c.a;
            d.playing = false;
            d.gate = 0;
            d.looping = false;
            d.primed = false;
            d.frac = 0;
            d.glideLen = 0;
            d.resetWhenSilent = false;
            d.jump(0, 64, true);
            for (int i = 0; i < DJ_PARAM_COUNT; i++) d.target[i] = d.cur[i] = kDefaults[i];
            if (phase != 0 && (tr.from == c.deck || tr.to == c.deck)) {
                // Посреди перехода одну песню заменили. Вторая остаётся одна, и её ручки не должны застыть на полпути: без голоса или без баса.
                if (phase == 2) settle(1 - c.deck);
                phase = 0;
                drums.on = false;
            }
            break;
        case Command::Voice:
            d.voice = c.frames == d.frames ? c.voice : nullptr;
            d.stems();
            break;
        case Command::Hush: {
            int64_t at = int64_t(c.a);
            if (!d.voice || at < 0 || at + c.frames > d.frames) break;
            const int64_t edge = std::min<int64_t>(256, c.frames / 2);
            for (int ch = 0; ch < 2; ch++) {
                int16_t *v = d.voice + ch * d.frames + at;
                for (int64_t i = 0; i < edge; i++) { v[i] = v[i] * (edge - i) / edge; v[c.frames - 1 - i] = v[c.frames - 1 - i] * (edge - i) / edge; }
                std::memset(v + edge, 0, size_t(c.frames - edge * 2) * sizeof(int16_t));
            }
            break;
        }
        case Command::Patch: {
            // Заменить кусочек песни на такой же по длине, не трогая воспроизведение.
            int64_t at = int64_t(c.a);
            if (d.buf && at >= 0 && at + c.frames <= d.frames) {
                std::memcpy(d.buf + at, c.buf, size_t(c.frames) * sizeof(float));
                std::memcpy(d.buf + d.frames + at, c.buf + c.frames, size_t(c.frames) * sizeof(float));
            }
            break;
        }
        case Command::Play:
            d.resetWhenSilent = false;
            if (c.on && !d.playing) { if (d.gate < 0.001f) d.jump(d.position(), 64, true); }
            d.playing = c.on && d.buf;
            break;
        case Command::Seek:
            if (phase == 1 && c.deck == tr.from) relax();
            d.jump(std::clamp(c.a, 0.0, double(d.frames)), 256, d.gate < 0.001f);
            break;
        case Command::Loop:
            d.looping = c.on;
            d.loopIn = c.a;
            d.loopOut = c.b;
            break;
        case Command::Set:
            d.target[c.param] = c.a;
            if (c.param == DJ_TEMPO) { d.glideLen = 0; if (phase == 1 && c.deck == tr.from) tr.pace = 0; }
            // Человек взялся за ручку: автоматика её отпускает.
            if (phase == 2)
                for (int i = 0; i < tr.laneCount; i++)
                    if (tr.lanes[i].deck == c.deck && tr.lanes[i].param == c.param) laneOff[i] = true;
            break;
        case Command::EchoTime: d.echoLen = std::clamp(int(c.a * sr), 200, kEchoSize - 1); break;
        case Command::Cue: d.cue = c.on; break;
        case Command::Master: master = c.a; break;
        case Command::Split: split = c.on; break;
        case Command::Arm:
            if (phase == 2) break; // уже идёт
            tr = *c.tr;
            std::memset(laneOff, 0, sizeof laneOff);
            phase = 1;
            leading = false;
            break;
        case Command::Disarm: if (phase == 1) { phase = 0; relax(); } break;
        }
    }

    float laneValue(const dj_lane &lane, double t) const {
        const dj_point *p = tr.points + lane.first;
        if (t <= p[0].time) return p[0].value;
        for (int i = 1; i < lane.count; i++)
            if (t < p[i].time) {
                double k = (t - p[i - 1].time) / (p[i].time - p[i - 1].time);
                return float(p[i - 1].value + (p[i].value - p[i - 1].value) * k);
            }
        return p[lane.count - 1].value;
    }

    // Переход кончился или оборвался. Дальше ручки никто не ведёт, поэтому каждая доходит до конца сейчас. Иначе голос, которому оставалось открыться, молчал бы до конца песни.
    void settle(int deck) {
        Deck &d = decks[deck];
        for (int i = 0; i < tr.laneCount; i++) {
            if (laneOff[i] || tr.lanes[i].deck != deck || tr.lanes[i].param == DJ_TEMPO) continue;
            // Новая песня приходит к своему концу, а старая, если осталась одна, возвращается как была.
            d.target[tr.lanes[i].param] = deck == tr.to ? tr.points[tr.lanes[i].first + tr.lanes[i].count - 1].value : kDefaults[tr.lanes[i].param];
        }
        const double back = deck == tr.to ? tr.tempoGlide : std::max(tr.tempoGlide, 4.0);
        if (back > 0 && d.target[DJ_TEMPO] != 1) { d.glideFrom = d.target[DJ_TEMPO]; d.glideT = 0; d.glideLen = back; }
    }

    // Сведение отменили на подъезде: темп так же мягко возвращается к своему.
    void relax() {
        Deck &d = decks[tr.from];
        if (leading && d.target[DJ_TEMPO] != 1) { d.glideFrom = d.target[DJ_TEMPO]; d.glideT = 0; d.glideLen = std::clamp(std::fabs(1 - double(d.glideFrom)) / 0.0025, 3.0, 30.0); }
        leading = false;
    }

    // Уходящий заранее подъезжает к общему темпу. Ведёт не время, а место в песне: к началу сведения темп встаёт ровно, с какого бы ни начали.
    void approach(Deck &a) {
        const double pos = a.position();
        if (tr.pace <= 0 || pos < tr.leadPos || pos >= tr.fromPos) return;
        if (!leading) { leading = true; leadAt = pos; leadFrom = a.target[DJ_TEMPO]; a.glideLen = 0; }
        const double k = std::clamp((pos - leadAt) / std::max(1.0, tr.fromPos - leadAt), 0.0, 1.0);
        a.target[DJ_TEMPO] = float(leadFrom + (tr.pace - leadFrom) * (0.5 - 0.5 * std::cos(M_PI * k)));
    }

    // Сколько кадров можно рендерить до ближайшего события, попутно запуская события.
    int events(int n) {
        if (phase == 1) {
            Deck &a = decks[tr.from];
            if (a.playing) {
                approach(a);
                double dist = tr.fromPos - a.position();
                if (dist <= 0 && dist > -4096) {
                    phase = 2;
                    elapsed = 0;
                    toStarted = false;
                    hit = 0;
                    drums.start(tr.drums);
                    a.echoLen = std::clamp(int(tr.echoTime * sr), 200, kEchoSize - 1);
                    a.looping = false;
                    Deck &b = decks[tr.to];
                    b.looping = false;
                    leading = false;
                    b.glideLen = 0;
                    for (int i = 0; i < tr.laneCount; i++) if (tr.lanes[i].deck == tr.from && tr.lanes[i].param == DJ_TEMPO) a.glideLen = 0;
                    b.resetWhenSilent = false;
                    // Второй трек сразу получает стартовые значения, без разгона.
                    for (int i = 0; i < DJ_PARAM_COUNT; i++) b.target[i] = b.cur[i] = kDefaults[i];
                    for (int i = 0; i < tr.laneCount; i++)
                        if (tr.lanes[i].deck == tr.to)
                            b.target[tr.lanes[i].param] = b.cur[tr.lanes[i].param] = laneValue(tr.lanes[i], 0);
                } else if (dist > 0) {
                    n = std::min(n, std::max(1, int(std::ceil(dist))));
                }
            }
        }
        if (phase == 2) {
            double t = elapsed / sr;
            int64_t startAt = std::llround(tr.toDelay * sr), stopAt = std::llround(tr.fromStop * sr);
            if (!toStarted) {
                if (elapsed >= startAt) {
                    Deck &b = decks[tr.to];
                    b.jump(tr.toPos, 48, true);
                    b.primed = false;
                    b.frac = 0;
                    b.playing = true;
                    b.gate = 1;
                    toStarted = true;
                } else n = std::min<int64_t>(n, startAt - elapsed);
            }
            while (hit < std::min<int>(tr.hitCount, DJ_MAX_HITS)) {
                int64_t at = std::llround(tr.hits[hit].time * sr);
                if (elapsed < at) { n = std::min<int64_t>(n, at - elapsed); break; }
                Deck &a = decks[tr.from];
                if (a.playing) a.jump(std::clamp(tr.hits[hit].pos, 0.0, double(a.frames)), 256, false);
                hit++;
            }
            for (int i = 0; i < tr.laneCount; i++)
                if (!laneOff[i])
                    decks[tr.lanes[i].deck].target[tr.lanes[i].param] = laneValue(tr.lanes[i], t);
            if (elapsed >= stopAt) {
                decks[tr.from].playing = false;
                decks[tr.from].resetWhenSilent = true;
                settle(tr.to);
                phase = 0;
                pubFinished.fetch_add(1, std::memory_order_relaxed);
            } else n = std::min<int64_t>(n, stopAt - elapsed);
        }
        return n;
    }

    void renderDeck(Deck &d, int n, float *mL, float *mR, float *cL, float *cR) {
        float x[2][kSub];
        const float gateStep = 1.f / (0.004f * sr);
        if (d.glideLen > 0) {
            // Прямая линия слышна изломами в начале и в конце, поэтому темп трогается и останавливается мягко.
            d.glideT += n / sr;
            double k = std::min(1.0, d.glideT / d.glideLen);
            d.target[DJ_TEMPO] = k < 1 ? float(d.glideFrom + (1 - d.glideFrom) * (0.5 - 0.5 * std::cos(M_PI * k))) : 1.f;
            if (k >= 1) d.glideLen = 0;
        }
        if (d.resetWhenSilent && d.gate <= 0) {
            d.resetWhenSilent = false;
            for (int i = 0; i < DJ_PARAM_COUNT; i++) d.target[i] = kDefaults[i];
        }
        float smooth = 1 - std::exp(-n / (0.006f * float(sr)));
        float fader0 = d.cur[DJ_FADER];
        for (int i = 0; i < DJ_PARAM_COUNT; i++) d.cur[i] += (d.target[i] - d.cur[i]) * smooth;
        d.cur[DJ_TEMPO] = d.target[DJ_TEMPO];
        d.cur[DJ_VINYL] = d.target[DJ_VINYL];
        d.cur[DJ_KEY] = d.target[DJ_KEY];
        d.stems();
        bool active = d.buf && (d.playing || d.gate > 0);
        double v = d.cur[DJ_VINYL] * std::clamp(d.cur[DJ_KEY], 0.5f, 2.f);
        if (std::fabs(v - 1) < 1e-4) { v = 1; if (d.frac < 0.02) d.frac = 0; }
        for (int i = 0; i < n; i++) {
            float l = 0, r = 0;
            if (active) {
                if (v > 0.001) d.sample(l, r, v);
                d.gate = std::clamp(d.gate + (d.playing ? gateStep : -gateStep), 0.f, 1.f);
                float g = d.gate * d.trim;
                l *= g;
                r *= g;
            }
            x[0][i] = l;
            x[1][i] = r;
        }
        if (active && d.position() >= d.frames) { d.playing = false; d.gate = 0; d.ended = true; }

        float f = d.cur[DJ_FILTER], wet = std::min(1.f, std::fabs(f) * 25);
        if (wet > 0.001f) {
            double a = std::fabs(f);
            d.svf.set(f < 0 ? 18000 * std::pow(140.0 / 18000, a) : 20 * std::pow(7000.0 / 20, a), sr);
        }
        float gl = d.cur[DJ_LOW], gm = d.cur[DJ_MID], gh = d.cur[DJ_HIGH];
        float lowE = 0, peak = 0;
        const float echoIn = d.cur[DJ_ECHO];
        for (int i = 0; i < n; i++) {
            float fader = fader0 + (d.cur[DJ_FADER] - fader0) * (i + 1) / n;
            int rd = (d.echoPos - d.echoLen + kEchoSize) & (kEchoSize - 1);
            float out[2];
            for (int ch = 0; ch < 2; ch++) {
                float s = x[ch][i];
                float low = d.ap.run(ch, d.lp1[1].run(ch, d.lp1[0].run(ch, s)));
                float rest = d.hp1[1].run(ch, d.hp1[0].run(ch, s));
                float mid = d.lp2[1].run(ch, d.lp2[0].run(ch, rest));
                float high = d.hp2[1].run(ch, d.hp2[0].run(ch, rest));
                s = low * gl + mid * gm + high * gh;
                if (wet > 0.001f) {
                    float lp, hp;
                    d.svf.run(ch, s, lp, hp);
                    s += ((f < 0 ? lp : hp) - s) * wet;
                }
                (ch ? cR : cL)[i] += d.cue ? s : 0;
                float e = d.echo[rd * 2 + ch];
                float fb = s * echoIn + e * 0.62f;
                d.echoLp[ch] += (fb - d.echoLp[ch]) * 0.45f;                 // повторы темнеют
                d.echoHp[ch] += (d.echoLp[ch] - d.echoHp[ch]) * 0.02f;       // и не гудят
                d.echo[d.echoPos * 2 + ch] = d.echoLp[ch] - d.echoHp[ch];
                out[ch] = s * fader + e;
                lowE += low * low * fader * fader;
                peak = std::max(peak, std::fabs(out[ch]));
            }
            d.echoPos = (d.echoPos + 1) & (kEchoSize - 1);
            mL[i] += out[0];
            mR[i] += out[1];
        }
        d.bass += (std::sqrt(lowE / n) - d.bass) * 0.08f;
        d.level = std::max(peak, d.level * 0.995f);
    }

    void render(float *L, float *R, int32_t total) {
        uint32_t t = tail.load(std::memory_order_relaxed), h = head.load(std::memory_order_acquire);
        for (; t != h; t++) apply(ring[t % kRing]);
        tail.store(t, std::memory_order_release);

        for (int done = 0; done < total;) {
            int n = events(std::min(kSub, total - done));
            float m[4][kSub] = {};
            for (auto &d : decks) renderDeck(d, n, m[0], m[1], m[2], m[3]);
            // После перехода тарелка ещё звенит, поэтому барабаны считаем всегда.
            for (int i = 0; i < n; i++) drums.run(phase == 2 ? (elapsed + i) / sr : -1, m[0][i], m[1][i]);
            if (phase == 2) elapsed += n;
            for (int i = 0; i < n; i++) {
                masterCur += (master - masterCur) * 0.002f;
                float a = m[0][i] * masterCur, b = m[1][i] * masterCur;
                float p = std::max(std::fabs(a), std::fabs(b));
                float want = p > 0.94f ? 0.94f / p : 1.f;
                limGain = want < limGain ? limGain + (want - limGain) * 0.12f : limGain + (1 - limGain) * 0.00008f;
                float in[4] = {a, b, m[2][i], m[3][i]}, o[4];
                for (int c = 0; c < 4; c++) { o[c] = delay[c][delayPos]; delay[c][delayPos] = in[c]; }
                delayPos = (delayPos + 1) % kLookahead;
                a = std::clamp(o[0] * limGain, -0.98f, 0.98f);
                b = std::clamp(o[1] * limGain, -0.98f, 0.98f);
                level = std::max(std::max(std::fabs(a), std::fabs(b)), level * 0.9998f);
                if (split) {
                    L[done + i] = (a + b) * 0.5f;
                    R[done + i] = std::clamp((o[2] + o[3]) * 0.5f, -0.98f, 0.98f);
                } else {
                    L[done + i] = a;
                    R[done + i] = b;
                }
            }
            done += n;
        }

        for (auto &d : decks) {
            d.pubPos.store(d.position(), std::memory_order_relaxed);
            d.pubFrames.store(d.frames, std::memory_order_relaxed);
            for (int i = 0; i < DJ_PARAM_COUNT; i++) d.pub[i].store(d.target[i], std::memory_order_relaxed);
            d.pubLevel.store(d.level, std::memory_order_relaxed);
            d.pubBass.store(d.bass, std::memory_order_relaxed);
            d.pubPlaying.store(d.playing, std::memory_order_relaxed);
            d.pubLoop.store(d.looping, std::memory_order_relaxed);
            d.pubEnded.store(d.ended, std::memory_order_relaxed);
        }
        pubPhase.store(phase, std::memory_order_relaxed);
        pubFrom.store(tr.from, std::memory_order_relaxed);
        pubTo.store(tr.to, std::memory_order_relaxed);
        pubElapsed.store(elapsed / sr, std::memory_order_relaxed);
        pubLevel.store(level, std::memory_order_relaxed);
        pubLim.store(limGain, std::memory_order_relaxed);
    }
};

extern "C" {

dj_core *dj_create(double sampleRate) { return new dj_core(sampleRate); }

void dj_destroy(dj_core *c) {
    for (auto &g : c->garbage) drop(g.second);
    for (auto *b : c->owned) drop(b);
    for (auto *b : c->ownedVoice) drop(b);
    delete c;
}

float *dj_alloc(int64_t frames) { return (float *)grab(size_t(std::max<int64_t>(frames, 1)) * 2 * sizeof(float)); }
void dj_release(float *s) { drop(s); }
void dj_pin(float *s) {
    if (!s) return;
    void *m = reinterpret_cast<char *>(s) - kPage;
    (void)mlock(m, *static_cast<size_t *>(m)); // munmap снимет сам
}

int16_t *dj_alloc_voice(int64_t frames) { return (int16_t *)grab(size_t(std::max<int64_t>(frames, 1)) * 2 * sizeof(int16_t)); }
void dj_release_voice(int16_t *s) { drop(s); }

void dj_voice(dj_core *c, int deck, int16_t *samples, int64_t frames) {
    if (!samples && !c->ownedVoice[deck]) return;
    Command m{Command::Voice};
    m.deck = deck;
    m.voice = samples;
    m.frames = samples ? frames : -1;
    c->push(m, c->ownedVoice[deck]);
    c->ownedVoice[deck] = samples;
    c->ownedVoiceFrames[deck] = samples ? frames : 0;
}
void dj_hush(dj_core *c, int deck, int64_t start, int64_t frames) {
    if (!c->ownedVoice[deck] || frames < 2) return;
    Command m{Command::Hush};
    m.deck = deck;
    m.a = double(start);
    m.frames = frames;
    c->push(m);
}

void dj_load(dj_core *c, int deck, float *samples, int64_t frames, float trim) {
    dj_voice(c, deck, nullptr, 0);
    Command m{Command::Load};
    m.deck = deck;
    m.buf = samples;
    m.frames = frames;
    m.a = trim;
    c->push(m, c->owned[deck]);
    c->owned[deck] = samples;
    c->ownedFrames[deck] = frames;
}
void dj_patch(dj_core *c, int deck, int64_t start, const float *samples, int64_t frames) {
    float *copy = static_cast<float *>(grab(size_t(frames) * 2 * sizeof(float)));
    std::memcpy(copy, samples, size_t(frames) * 2 * sizeof(float));
    Command m{Command::Patch};
    m.deck = deck;
    m.a = double(start);
    m.buf = copy;
    m.frames = frames;
    c->push(m, copy);
}
void dj_play(dj_core *c, int deck, bool on) { Command m{Command::Play}; m.deck = deck; m.on = on; c->push(m); }
void dj_seek(dj_core *c, int deck, double f) { Command m{Command::Seek}; m.deck = deck; m.a = f; c->push(m); }
void dj_loop(dj_core *c, int deck, bool on, double s, double e) {
    Command m{Command::Loop};
    m.deck = deck;
    m.on = on;
    m.a = s;
    m.b = e;
    c->push(m);
}
void dj_set(dj_core *c, int deck, dj_param p, float v) {
    Command m{Command::Set};
    m.deck = deck;
    m.param = p;
    m.a = v;
    c->push(m);
}
void dj_set_echo_time(dj_core *c, int deck, double s) { Command m{Command::EchoTime}; m.deck = deck; m.a = s; c->push(m); }
void dj_set_cue(dj_core *c, int deck, bool on) { Command m{Command::Cue}; m.deck = deck; m.on = on; c->push(m); }
void dj_set_master(dj_core *c, float g) { Command m{Command::Master}; m.a = g; c->push(m); }
void dj_set_split(dj_core *c, bool on) { Command m{Command::Split}; m.on = on; c->push(m); }
void dj_arm(dj_core *c, const dj_transition *t) {
    auto *copy = (dj_transition *)grab(sizeof(dj_transition));
    *copy = *t;
    Command m{Command::Arm};
    m.tr = copy;
    c->push(m, copy);
}
void dj_disarm(dj_core *c) { c->push(Command{Command::Disarm}); }
void dj_hold(dj_core *c, dj_held *o) {
    c->readers.fetch_add(1, std::memory_order_acq_rel);
    for (int i = 0; i < DJ_DECKS; i++) o[i] = {c->owned[i], c->ownedVoiceFrames[i] == c->ownedFrames[i] ? c->ownedVoice[i] : nullptr, c->ownedFrames[i]};
}
void dj_let(dj_core *c) { c->readers.fetch_sub(1, std::memory_order_acq_rel); }

void dj_deck_get(dj_core *c, int i, dj_deck_state *o) {
    Deck &d = c->decks[i];
    o->position = d.pubPos.load(std::memory_order_relaxed);
    o->frames = double(d.pubFrames.load(std::memory_order_relaxed));
    for (int p = 0; p < DJ_PARAM_COUNT; p++) o->params[p] = d.pub[p].load(std::memory_order_relaxed);
    o->level = d.pubLevel.load(std::memory_order_relaxed);
    o->bass = d.pubBass.load(std::memory_order_relaxed);
    o->playing = d.pubPlaying.load(std::memory_order_relaxed);
    o->looping = d.pubLoop.load(std::memory_order_relaxed);
    o->ended = d.pubEnded.load(std::memory_order_relaxed);
}
void dj_mix_get(dj_core *c, dj_mix_state *o) {
    o->phase = c->pubPhase.load(std::memory_order_relaxed);
    o->from = c->pubFrom.load(std::memory_order_relaxed);
    o->to = c->pubTo.load(std::memory_order_relaxed);
    o->elapsed = c->pubElapsed.load(std::memory_order_relaxed);
    o->finished = c->pubFinished.load(std::memory_order_relaxed);
    o->level = c->pubLevel.load(std::memory_order_relaxed);
    o->limiter = c->pubLim.load(std::memory_order_relaxed);
}
void dj_render(dj_core *c, float *l, float *r, int32_t n) { c->render(l, r, n); }
}
