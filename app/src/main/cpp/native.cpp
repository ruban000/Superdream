#include <jni.h>
#include <cstdint>
#include <string>
#include <vector>
#include <mutex>

extern "C" {
#include "../../../../ios/Platform/Core/GameCore.h"
}

static std::mutex coreMutex;
static std::vector<jint> framePixels;

static std::string toString(JNIEnv *env, jstring value) {
    if (!value) return {};
    const char *chars = env->GetStringUTFChars(value, nullptr);
    if (!chars) return {};
    std::string result(chars);
    env->ReleaseStringUTFChars(value, chars);
    return result;
}

extern "C" JNIEXPORT jint JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeBoot(JNIEnv *env, jclass, jstring rom, jstring save) {
    std::lock_guard<std::mutex> lock(coreMutex);
    const auto romPath = toString(env, rom);
    const auto savePath = toString(env, save);
    const int stateSize = gameBoot(romPath.c_str(), savePath.c_str());
    framePixels.clear();
    return stateSize > 0 ? 1 : 0;
}

extern "C" JNIEXPORT void JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeStep(JNIEnv *, jclass, jint buttons) {
    std::lock_guard<std::mutex> lock(coreMutex);
    if (gameWidth() > 0) gameStep(buttons);
}

extern "C" JNIEXPORT jintArray JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeFrame(JNIEnv *env, jclass) {
    std::lock_guard<std::mutex> lock(coreMutex);
    const int width = gameWidth(), height = gameHeight();
    if (width <= 0 || height <= 0) return nullptr;
    const auto *pixels = gameVideo();
    const size_t count = static_cast<size_t>(width) * height;
    framePixels.resize(count);
    for (size_t i = 0; i < count; ++i) framePixels[i] = static_cast<jint>(pixels[i]);
    jintArray result = env->NewIntArray(static_cast<jsize>(count));
    if (result) env->SetIntArrayRegion(result, 0, static_cast<jsize>(count), framePixels.data());
    return result;
}

extern "C" JNIEXPORT jint JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeWidth(JNIEnv *, jclass) {
    std::lock_guard<std::mutex> lock(coreMutex); return gameWidth();
}
extern "C" JNIEXPORT jint JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeHeight(JNIEnv *, jclass) {
    std::lock_guard<std::mutex> lock(coreMutex); return gameHeight();
}
extern "C" JNIEXPORT void JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeClose(JNIEnv *, jclass) {
    std::lock_guard<std::mutex> lock(coreMutex); gameClose(); framePixels.clear();
}
