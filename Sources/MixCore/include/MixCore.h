#ifndef MIXCORE_H
#define MIXCORE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DJ_DECKS 2
#define DJ_MAX_LANES 16
#define DJ_MAX_POINTS 128
#define DJ_MAX_HITS 32

typedef struct dj_core dj_core;

// Параметры деки, которыми управляют и ручки, и автопереход.
typedef enum {
    DJ_FADER = 0,  // 0...1
    DJ_LOW,        // 0...2, 1 = без изменений
    DJ_MID,
    DJ_HIGH,
    DJ_FILTER,     // -1 низкие ("под водой") ... 0 выкл ... +1 только верх
    DJ_ECHO,       // посыл в эхо 0...1
    DJ_VINYL,      // скорость пластинки, 1 = норма, 0 = стоп (высота тона падает)
    DJ_TEMPO,      // темп без изменения тональности
    DJ_VOICE,      // голос отдельно от музыки, 0...1. Работает, когда загружен dj_voice
    DJ_BEAT,       // музыка без голоса, 0...1
    DJ_KEY,        // высота тона без изменения темпа, 1 = своя, 2^(1/12) = на полтона выше
    DJ_PARAM_COUNT
} dj_param;

typedef struct { double time; float value; } dj_point;
typedef struct { int32_t deck, param, first, count; } dj_lane;
// Повтор слова: в секунду time первый трек прыгает на кадр pos и играет оттуда.
typedef struct { double time, pos; } dj_hit;

// Барабаны, которые держат танец, пока один трек сменяет другой. Время от начала перехода.
typedef struct {
    int32_t beats;             // сколько ударов всего, 0 = без барабанов
    double start;              // секунда первого удара
    double bpmFrom, bpmTo;
    double rampFrom, rampTo;   // между этими секундами темп плавно меняется
    float kick, rise;          // громкость бочки и нарастания, 0...1
} dj_drums;

// Переход. Время линий считается в секундах от его начала.
typedef struct {
    int32_t from, to;
    double fromPos;    // кадр первого трека, с которого начинается переход
    double toPos;      // кадр второго трека, с которого он вступает
    double leadPos;    // кадр первого, с которого он начинает подъезжать к темпу pace. Ровно к fromPos он в нём и окажется
    float pace;        // 0 = темп до перехода не трогать
    double toDelay;    // через сколько секунд вступает второй
    double fromStop;   // когда первый трек останавливается, это и есть конец перехода
    double tempoGlide; // за сколько секунд после перехода второй возвращается к своему темпу
    double echoTime;   // секунды
    dj_drums drums;
    int32_t laneCount;
    dj_lane lanes[DJ_MAX_LANES];
    dj_point points[DJ_MAX_POINTS];
    int32_t hitCount;
    dj_hit hits[DJ_MAX_HITS];
} dj_transition;

typedef struct {
    double position;   // кадры
    double frames;     // длина трека
    float params[DJ_PARAM_COUNT];
    float level;       // громкость после фейдера
    float bass;        // энергия баса, для анимаций
    bool playing;
    bool looping;
    bool ended;
} dj_deck_state;

typedef struct {
    int32_t phase;     // 0 нет, 1 ждёт точку, 2 идёт
    int32_t from, to;
    double elapsed;    // секунды
    uint32_t finished; // счётчик законченных переходов
    float level, limiter;
} dj_mix_state;

dj_core *dj_create(double sampleRate);
void dj_destroy(dj_core *core);

// Буфер на frames стерео-кадров: сначала весь левый канал, потом весь правый.
float *dj_alloc(int64_t frames);
void dj_release(float *samples);
// Держать буфер в памяти, пока его не освободят. Не вышло, не страшно: играет как раньше.
void dj_pin(float *samples);

// Всё ниже вызывается только с главного потока.
void dj_load(dj_core *core, int deck, float *samples, int64_t frames, float trim); // забирает буфер себе
// Заменить кусок песни (левый канал, потом правый) прямо во время игры.
void dj_patch(dj_core *_Nonnull, int deck, int64_t start, const float *_Nonnull samples, int64_t frames);
// Голос этой же песни отдельно (левый канал, потом правый), забирает буфер себе. NULL убирает. Буфер из dj_alloc_voice.
int16_t *_Nullable dj_alloc_voice(int64_t frames);
void dj_release_voice(int16_t *_Nullable samples);
void dj_voice(dj_core *_Nonnull core, int deck, int16_t *_Nullable samples, int64_t frames);
// Заглушить голос на куске песни: там мат.
void dj_hush(dj_core *_Nonnull core, int deck, int64_t start, int64_t frames);
void dj_play(dj_core *core, int deck, bool on);
void dj_seek(dj_core *core, int deck, double frame);
void dj_loop(dj_core *core, int deck, bool on, double start, double end);
void dj_set(dj_core *core, int deck, dj_param param, float value);
void dj_set_echo_time(dj_core *core, int deck, double seconds);
void dj_set_cue(dj_core *core, int deck, bool on);
void dj_set_master(dj_core *core, float gain);
// Один разъём на двоих: левый канал в зал, правый в наушники.
void dj_set_split(dj_core *core, bool on);
void dj_arm(dj_core *core, const dj_transition *transition);
void dj_disarm(dj_core *core);

// Придержать песни на деках, пока другой поток снимает с них копию для наушников. Сам звук это не трогает.
// Взять можно только с главного потока, отпустить с любого.
typedef struct { const float *_Nullable song; const int16_t *_Nullable voice; int64_t frames; } dj_held;
void dj_hold(dj_core *_Nonnull core, dj_held *_Nonnull out); // out на DJ_DECKS штук
void dj_let(dj_core *_Nonnull core);

void dj_deck_get(dj_core *core, int deck, dj_deck_state *out);
void dj_mix_get(dj_core *core, dj_mix_state *out);

// Звуковой поток.
void dj_render(dj_core *core, float *left, float *right, int32_t frames);

#ifdef __cplusplus
}
#endif
#endif
