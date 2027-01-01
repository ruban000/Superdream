#include <jni.h>
#include <cstdint>
#include <string>
#include <mutex>
#include <vector>

extern "C" {
#include "../../../../ios/Platform/Core/GameCore.h"
}

static std::mutex coreMutex;
static std::vector<jint> convertedFrame;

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
    return stateSize > 0 ? 1 : 0;
}

extern "C" JNIEXPORT void JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeStep(JNIEnv *, jclass, jint buttons) {
    std::lock_guard<std::mutex> lock(coreMutex);
    if (gameWidth() > 0) gameStep(buttons);
}

extern "C" JNIEXPORT jboolean JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeCopyFrame(JNIEnv *env, jclass, jintArray destination) {
    std::lock_guard<std::mutex> lock(coreMutex);
    const int width = gameWidth(), height = gameHeight();
    if (width <= 0 || height <= 0 || !destination) return JNI_FALSE;
    const jsize required = static_cast<jsize>(width * height);
    if (env->GetArrayLength(destination) != required) return JNI_FALSE;
    // mGBA framebuffer bytes are RGBA; Android Bitmap needs opaque ARGB.
    const uint32_t *source = gameVideo();
    convertedFrame.resize(static_cast<size_t>(required));
    for (jsize i = 0; i < required; ++i) {
        const uint32_t pixel = source[i];
        const uint32_t red = pixel & 0xFFu;
        const uint32_t green = (pixel >> 8) & 0xFFu;
        const uint32_t blue = (pixel >> 16) & 0xFFu;
        convertedFrame[static_cast<size_t>(i)] =
            static_cast<jint>(0xFF000000u | (red << 16) | (green << 8) | blue);
    }
    env->SetIntArrayRegion(destination, 0, required, convertedFrame.data());
    return JNI_TRUE;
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
    std::lock_guard<std::mutex> lock(coreMutex); gameClose();
}
