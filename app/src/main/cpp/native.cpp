#include <jni.h>
#include <cstdint>
#include <string>
#include <mutex>
#include <vector>

extern "C" {
#include "../../../../ios/Platform/Core/GameCore.h"
#include "../../../../ios/Platform/Core/GameRead.h"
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

// Snapshot the live Emerald field without exposing pointers into emulated RAM.
// Layout: 8 header integers, followed by 16 actor records of 8 integers each.
// Actor record: object ID, x, z, previous x, previous z, facing, action, graphic.
extern "C" JNIEXPORT jboolean JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeReadEmeraldField(JNIEnv *env, jclass, jintArray destination) {
    std::lock_guard<std::mutex> lock(coreMutex);
    constexpr jsize HEADER = 8;
    constexpr jsize ACTORS = 16;
    constexpr jsize STRIDE = 8;
    constexpr jsize REQUIRED = HEADER + ACTORS * STRIDE;
    if (!destination || env->GetArrayLength(destination) < REQUIRED) return JNI_FALSE;
    const GameReadPort *read = gameReadFrame();
    if (!read || !read->advanced || read->crc32 != 0x1f1c08fb) return JNI_FALSE;

    jint snapshot[REQUIRED] = {};
    snapshot[0] = 0x5344454d; // "SDEM"
    snapshot[1] = static_cast<jint>(read->frame);
    snapshot[2] = static_cast<jint>(read->crc32);
    const unsigned callback = read->word(0x030022c4);
    snapshot[6] = static_cast<jint>(callback);
    if (callback != 0x08085e5d) {
        env->SetIntArrayRegion(destination, 0, REQUIRED, snapshot);
        return JNI_TRUE;
    }

    const unsigned save = read->word(0x03005d8c);
    if ((save & 3) || save < 0x02000000 || save > 0x02040000 - 0x1400) return JNI_FALSE;
    const unsigned map = read->half(save + 4);
    const unsigned group = map & 255;
    if (group >= 34) return JNI_FALSE;
    const unsigned table = read->word(0x08486578 + group * 4);
    if (table < 0x08000000 || table >= 0x09000000) return JNI_FALSE;
    const unsigned header = read->word(table + (map >> 8) * 4);
    if (header < 0x08000000 || header >= 0x09000000) return JNI_FALSE;
    const unsigned layout = read->word(0x02037318);
    if (layout < 0x08000000 || layout >= 0x09000000 || layout != read->word(header)) return JNI_FALSE;
    const unsigned width = read->word(layout), height = read->word(layout + 4);
    if (!width || !height || width > 1024 || height > 1024 || (width + 15) * (height + 14) > 10240) return JNI_FALSE;
    snapshot[3] = static_cast<jint>(map);
    snapshot[4] = static_cast<jint>(width);
    snapshot[5] = static_cast<jint>(height);

    int count = 0;
    for (unsigned i = 0; i < ACTORS; ++i) {
        const unsigned object = 0x02037350 + i * 36;
        const unsigned id = read->byte(object + 8);
        const unsigned slot = read->byte(object + 4);
        if (!(read->byte(object) & 1) || slot >= 64) continue;
        const unsigned sprite = 0x02020630 + 68 * slot;
        const jsize base = HEADER + count * STRIDE;
        snapshot[base] = static_cast<jint>(id);
        snapshot[base + 1] = static_cast<int16_t>(read->half(object + 16)) - 7;
        snapshot[base + 2] = static_cast<int16_t>(read->half(object + 18)) - 7;
        snapshot[base + 3] = static_cast<int16_t>(read->half(object + 20)) - 7;
        snapshot[base + 4] = static_cast<int16_t>(read->half(object + 22)) - 7;
        snapshot[base + 5] = static_cast<jint>(read->byte(object + 24) & 15);
        snapshot[base + 6] = static_cast<jint>(read->byte(object + 28));
        snapshot[base + 7] = static_cast<jint>(read->byte(object + 5));
        if (id == 255) snapshot[7] = count;
        ++count;
    }
    snapshot[7] = (snapshot[7] & 0xffff) | (count << 16);
    env->SetIntArrayRegion(destination, 0, REQUIRED, snapshot);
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
