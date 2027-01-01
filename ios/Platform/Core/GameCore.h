#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// One core, one owner on the display thread.
void gameAudio(float *left,float *right,uint32_t frames);
void gameClearAudio(void);
void gameClose(void);
int gameWidth(void);
int gameHeight(void);
double gameRate(void);
void gameSetFastForward(bool enabled);
bool gameRecognizes(const char *path);
int gameBoot(const char *rom, const char *save);
bool gameRestore(const void *data, size_t length);
bool gameSave(void *data);
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_MACCATALYST || defined(STUDIO_CHECKPOINT_TEST)
// Mac reference host only. The core owns the size of its flat state.
size_t macCheckpointSize(void);
#endif
#endif
void gameStep(int buttons);
const uint32_t *gameVideo(void);
// Host clock override for deterministic replays. Does not change save data.
void gameSetClock(bool fixed, int64_t milliseconds);
