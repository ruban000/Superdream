#include <algorithm>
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


// Read the live English Emerald field printer for the Android HD dialogue HUD.
// This is read-only: the emulated game remains the owner of text timing and input.
extern "C" JNIEXPORT jstring JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeReadEmeraldDialogue(JNIEnv *env, jclass) {
    std::lock_guard<std::mutex> lock(coreMutex);
    const GameReadPort *r = gameReadFrame();
    if (!r || !r->advanced || r->crc32 != 0x1f1c08fb) return nullptr;
    auto byte = [&](unsigned a) { return r->byte(a); };
    auto half = [&](unsigned a) { return r->half(a); };
    auto word = [&](unsigned a) { return r->word(a); };
    // Match Emerald's field callback, visible message frame and text printer.
    if (word(0x030022c4) != 0x08085e5d || !byte(0x03000f2c) ||
        ((half(0x04000000) & 0x180) != 0x100) || half(0x04000008) != 0x1f08)
        return nullptr;
    if (word(0x0600fb80) != 0xf203f201 ||
        word(0x0600fb80 + 68) != 0xf195f194 ||
        word(0x0600fb80 + 5*64) != 0xfa03fa01) return nullptr;
    const unsigned begin=0x02021fc4, printer=0x020201b0, cursor=word(printer);
    if (cursor <= begin || cursor > begin+1000 || byte(printer+4)!=0 ||
        byte(printer+5)!=1 || byte(printer+28)>6) return nullptr;
    const bool active=byte(printer+27)==1;
    if (!active && byte(cursor-1)!=0xff) return nullptr;

    std::string out;
    out.reserve(160);
    auto glyph=[&](unsigned c)->const char* {
        static const char* upper[]={"A","B","C","D","E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z"};
        static const char* lower[]={"a","b","c","d","e","f","g","h","i","j","k","l","m","n","o","p","q","r","s","t","u","v","w","x","y","z"};
        static const char* digits[]={"0","1","2","3","4","5","6","7","8","9"};
        if(c>=187&&c<=212)return upper[c-187];
        if(c>=213&&c<=238)return lower[c-213];
        if(c>=161&&c<=170)return digits[c-161];
        switch(c){
            case 0:return " "; case 0x06:return "É"; case 0x1b:return "é";
            case 0x2d:return "&"; case 0x2e:return "+"; case 0x35:return "=";
            case 0x36:return ";"; case 0x51:return "¿"; case 0x52:return "¡";
            case 0x53:return "PK"; case 0x54:return "MN"; case 0x5b:return "%";
            case 0x5c:return "("; case 0x5d:return ")"; case 0x68:return "â";
            case 0x6f:return "í"; case 0x79:return "↑"; case 0x7a:return "↓";
            case 0x7b:return "←"; case 0x7c:return "→"; case 0xab:return "!";
            case 0xac:return "?"; case 0xad:return "."; case 0xae:return "-";
            case 0xaf:return "·"; case 0xb0:return "…"; case 0xb1:return "“";
            case 0xb2:return "”"; case 0xb3:return "‘"; case 0xb4:return "’";
            case 0xb5:return "♂"; case 0xb6:return "♀"; case 0xb7:return "₽";
            case 0xb8:return ","; case 0xb9:return "×"; case 0xba:return "/";
            case 0xef:return "▶"; case 0xf0:return ":"; case 0xf1:return "Ä";
            case 0xf2:return "Ö"; case 0xf3:return "Ü"; case 0xf4:return "ä";
            case 0xf5:return "ö"; case 0xf6:return "ü"; default:return nullptr;
        }
    };
    for(unsigned p=begin;p<cursor;){
        unsigned c=byte(p++);
        if(c==0xff) break;
        if(c==0xfb) continue;
        if(c==0xfa){ if(out.find('\n')==std::string::npos)return nullptr; out.erase(0,out.find('\n')+1); out.push_back('\n'); continue; }
        if(c==0xfe){ if(out.find('\n')!=std::string::npos)return nullptr; out.push_back('\n'); continue; }
        if(c==0xfc){
            if(p>=cursor)return nullptr;
            unsigned control=byte(p++), skip=0;
            switch(control){
                case 1:case 2:case 3:case 5:case 8:skip=1;break;
                case 4:skip=3;break;
                case 9:case 10:case 23:case 24:skip=0;break;
                case 11:case 16:skip=2;break;
                default:return nullptr;
            }
            if(p+skip>cursor)return nullptr;
            p+=skip;continue;
        }
        const char *g=glyph(c);
        if(!g)return nullptr;
        out+=g;
        if(out.size()>380)return nullptr;
    }
    if(out.empty())return nullptr;
    return env->NewStringUTF(out.c_str());
}

// Read the cartridge-owned Emerald Start menu. Android only presents it;
// the original game still owns selection, transitions and button handling.
extern "C" JNIEXPORT jboolean JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeReadEmeraldStartMenu(JNIEnv *env, jclass, jintArray destination) {
    if (!destination || env->GetArrayLength(destination) < 11) return JNI_FALSE;
    std::lock_guard<std::mutex> lock(coreMutex);
    const GameReadPort *r = gameReadFrame();
    if (!r || !r->advanced || r->crc32 != 0x1f1c08fb ||
        r->word(0x030022c4) != 0x08085e5d || !r->byte(0x03000f2c)) return JNI_FALSE;
    bool taskFound = false;
    for (unsigned i=0; i<16; ++i) {
        const unsigned t=0x03005e00+i*40;
        if (!r->byte(t+4)) continue;
        const unsigned fn=r->word(t);
        if (fn==0x0809f9b5 || fn==0x0809fa35 || fn==0x080af661) { taskFound=true; break; }
    }
    if (!taskFound) return JNI_FALSE;
    const unsigned count=r->byte(0x0203760f), cursor=r->byte(0x0203760e);
    if (count<5 || count>8 || cursor>=count ||
        r->byte(0x0203cd92)!=cursor || r->byte(0x0203cd94)!=count-1) return JNI_FALSE;
    jint out[11]={}; out[0]=0x5344534d; out[1]=static_cast<jint>(count); out[2]=static_cast<jint>(cursor);
    static const unsigned safari[7]={8,0,1,2,4,6,7};
    const bool safariMenu = r->byte(0x02037610)==8;
    if (safariMenu && count!=7) return JNI_FALSE;
    for (unsigned i=0;i<count;i++) {
        const unsigned action=r->byte(0x02037610+i);
        if (action>12) return JNI_FALSE;
        if (safariMenu) { if (action!=safari[i]) return JNI_FALSE; }
        else if (i && action<=static_cast<unsigned>(out[3+i-1])) return JNI_FALSE;
        out[3+i]=static_cast<jint>(action);
    }
    env->SetIntArrayRegion(destination,0,11,out);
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


// Read the active local Emerald battle directly from the live GBA battle structs.
// Layout mirrors BattleReader.c; this is read-only and only accepts English Emerald rev 0.
extern "C" JNIEXPORT jboolean JNICALL
Java_ai_dreamslate_superdream_MainActivity_nativeReadEmeraldBattle(JNIEnv *env, jclass, jintArray destination) {
    if (!destination || env->GetArrayLength(destination) < 26) return JNI_FALSE;
    std::lock_guard<std::mutex> lock(coreMutex);
    const GameReadPort *r = gameReadFrame();
    if (!r || !r->advanced || r->crc32 != 0x1f1c08fb ||
        r->word(0x030022c4) != 0x08038421) return JNI_FALSE;
    jint out[26] = {};
    out[0] = 0x53444254; // SDBT
    out[1] = 1;
    out[2] = static_cast<jint>(r->word(0x02022fec));
    int count = std::min(4, static_cast<int>(r->byte(0x0202406c)));
    if (count < 1) return JNI_FALSE;
    out[3] = count;
    for (int i = 0; i < count; ++i) {
        const unsigned p = 0x02024084 + 88 * i;
        const int species = r->half(p);
        const int hp = r->half(p + 40);
        const int level = r->byte(p + 42);
        const int maxHp = r->half(p + 44);
        if (species < 1 || species > 411 || hp > maxHp || maxHp < 1 || level < 1 || level > 100)
            return JNI_FALSE;
        const int b = 4 + i * 5;
        out[b] = species; out[b + 1] = hp; out[b + 2] = maxHp;
        out[b + 3] = level; out[b + 4] = (i & 1);
    }
    env->SetIntArrayRegion(destination, 0, 26, out);
    return JNI_TRUE;
}
