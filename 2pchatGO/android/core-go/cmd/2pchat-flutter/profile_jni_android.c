#include <jni.h>
#include <sys/syscall.h>
#include <unistd.h>

extern void PreviewFree(char *data);

extern char *EngineOpenSeed(unsigned char *seed, int size, char *state_dir);

JNIEXPORT jstring JNICALL
Java_org_twopchat_twopchat_1preview_PreviewIdentity_openEngineNative(
    JNIEnv *env, jobject self, jbyteArray material, jstring state_dir) {
    const int seed_size = 32;
    jbyte seed[32] = {0};
    if (!material || !state_dir || (*env)->GetArrayLength(env, material) != seed_size) {
        return NULL;
    }
    const char *dir = (*env)->GetStringUTFChars(env, state_dir, NULL);
    if (!dir) {
        return NULL;
    }
    (*env)->GetByteArrayRegion(env, material, 0, seed_size, seed);
    char *reply = NULL;
    if (!(*env)->ExceptionCheck(env)) {
        reply = EngineOpenSeed((unsigned char *)seed, seed_size, (char *)dir);
    }
    volatile jbyte *sensitive = seed;
    for (int i = 0; i < seed_size; ++i) {
        sensitive[i] = 0;
    }
    (*env)->ReleaseStringUTFChars(env, state_dir, dir);
    if (!reply) {
        return NULL;
    }
    jstring response = (*env)->NewStringUTF(env, reply);
    PreviewFree(reply);
    return response;
}

extern int EngineRestoredSeed(unsigned char *buffer, int size);

// Copies the seed of the backup that is open to target.
JNIEXPORT jboolean JNICALL
Java_org_twopchat_twopchat_1preview_PreviewIdentity_restoredSeedNative(
    JNIEnv *env, jobject self, jbyteArray target) {
    const int seed_size = 32;
    jbyte seed[32] = {0};
    if (!target || (*env)->GetArrayLength(env, target) != seed_size) {
        return JNI_FALSE;
    }
    jboolean done = EngineRestoredSeed((unsigned char *)seed, seed_size) == 0;
    if (done) {
        (*env)->SetByteArrayRegion(env, target, 0, seed_size, seed);
    }
    volatile jbyte *sensitive = seed;
    for (int i = 0; i < seed_size; ++i) {
        sensitive[i] = 0;
    }
    return done;
}

extern long long EngineMediaSize(long long handle);
extern int EngineMediaRead(long long handle, long long offset, unsigned char *buffer, int size);

JNIEXPORT jlong JNICALL
Java_org_twopchat_twopchat_1preview_SealedMedia_sizeNative(JNIEnv *env, jclass self, jlong handle) {
    return EngineMediaSize(handle);
}

// Reads in pieces: the Java array is never pinned while Go works.
JNIEXPORT jint JNICALL
Java_org_twopchat_twopchat_1preview_SealedMedia_readNative(
    JNIEnv *env, jclass self, jlong handle, jlong position, jbyteArray target, jint offset, jint size) {
    unsigned char piece[16384];
    if (!target || offset < 0 || size < 0 || offset > (*env)->GetArrayLength(env, target) - size) {
        return -1;
    }
    int done = 0;
    while (done < size) {
        int wanted = size - done < (int)sizeof piece ? size - done : (int)sizeof piece;
        int got = EngineMediaRead(handle, position + done, piece, wanted);
        if (got < 0) {
            return -1;
        }
        if (got == 0) {
            break;
        }
        (*env)->SetByteArrayRegion(env, target, offset + done, got, (const jbyte *)piece);
        done += got;
    }
    return done;
}

extern long long EngineMediaCreate(void);
extern int EngineMediaWrite(long long handle, long long offset, unsigned char *buffer, int size);
extern void EngineMediaClose(long long handle);

// A file that lives in memory only, for a muxer that needs a descriptor.
JNIEXPORT jint JNICALL
Java_org_twopchat_twopchat_1preview_VideoTranscoder_memoryFileNative(JNIEnv *env, jclass self) {
    return (jint)syscall(__NR_memfd_create, "video", 1 /* MFD_CLOEXEC */);
}

// Moves a file that lives in memory into the engine. Returns the handle, or -1.
JNIEXPORT jlong JNICALL
Java_org_twopchat_twopchat_1preview_VideoTranscoder_draftNative(JNIEnv *env, jclass self, jint file) {
    unsigned char piece[16384];
    long long handle = EngineMediaCreate();
    long long at = 0;
    for (;;) {
        ssize_t got = pread64(file, piece, sizeof piece, at);
        if (got == 0) {
            break;
        }
        if (got < 0 || EngineMediaWrite(handle, at, piece, (int)got) < 0) {
            EngineMediaClose(handle);
            handle = -1;
            break;
        }
        at += got;
    }
    return handle;
}
