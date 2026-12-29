// Neither PCM nor transcripts go to a file.
#include <android/asset_manager_jni.h>
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "tinyasr.h"
#include "tinylid.h"

#define JNI(name) Java_org_twopchat_twopchat_1preview_TinyAsr_##name

typedef struct {
    tinyasr_models *model;
    tinyasr_file *file;
} Recording;

static void release(Recording *r) {
    if (!r) return;
    tinyasr_file_free(r->file);
    tinyasr_free(r->model);
    free(r);
}

static AAsset *asset(AAssetManager *manager, const char *path) {
    AAsset *a = AAssetManager_open(manager, path, AASSET_MODE_BUFFER);
    if (a && !AAsset_getBuffer(a)) {
        AAsset_close(a);
        return NULL;
    }
    return a;
}

// The first block doubles as the sample for language identification.
JNIEXPORT jstring JNICALL JNI(detect)(JNIEnv *env, jobject self, jobject assets,
                                    jfloatArray samples, jint count, jstring candidates) {
    AAssetManager *manager = AAssetManager_fromJava(env, assets);
    if (!manager || count < 1 || count > (*env)->GetArrayLength(env, samples)) return NULL;
    AAsset *vad = asset(manager, "asr/silero_vad.onnx");
    if (!vad) return NULL;
    AAsset *lid = asset(manager, "asr/tinylid.bin");
    TinylidModel *detector = lid ? tinylid_load(AAsset_getBuffer(lid), AAsset_getLength(lid)) : NULL;
    if (lid) AAsset_close(lid);
    char lang[32] = {0};
    int detected = -1;
    if (detector && tinylid_set_vad(detector, AAsset_getBuffer(vad), AAsset_getLength(vad)) == 0) {
        jfloat *pcm = (*env)->GetFloatArrayElements(env, samples, NULL);
        if (pcm) {
            const char *codes = (*env)->GetStringUTFChars(env, candidates, NULL);
            if (codes) {
                detected = tinylid_detect(detector, pcm, count, codes, lang, sizeof lang, NULL);
                (*env)->ReleaseStringUTFChars(env, candidates, codes);
            }
            (*env)->ReleaseFloatArrayElements(env, samples, pcm, JNI_ABORT);
        }
    }
    if (detector) tinylid_free(detector);
    AAsset_close(vad);
    return detected < 0 ? NULL : (*env)->NewStringUTF(env, lang);
}

JNIEXPORT jlong JNICALL JNI(begin)(JNIEnv *env, jobject self, jobject assets,
                                   jstring language, jobject buffer) {
    AAssetManager *manager = AAssetManager_fromJava(env, assets);
    if (!manager) return 0;
    AAsset *vad = asset(manager, "asr/silero_vad.onnx");
    if (!vad) return 0;
    Recording *r = calloc(1, sizeof(*r));
    AAsset *asr = !buffer ? asset(manager, "asr/en-ru-uk.tzf") : NULL;
    char error[512];
    const void *data = buffer ? (*env)->GetDirectBufferAddress(env, buffer)
                              : asr ? AAsset_getBuffer(asr) : NULL;
    jlong size = buffer ? (*env)->GetDirectBufferCapacity(env, buffer)
                        : asr ? AAsset_getLength(asr) : 0;
    if (r && data && size > 0) {
        r->model = tinyasr_load(data, size,
                                AAsset_getBuffer(vad), AAsset_getLength(vad), error, sizeof error);
    }
    if (asr) AAsset_close(asr);
    AAsset_close(vad);
    if (r && r->model) {
        tinyasr_set_threads(r->model, 2);
        const char *lang = (*env)->GetStringUTFChars(env, language, NULL);
        if (lang) {
            r->file = tinyasr_file_new(r->model, lang, 0, error, sizeof error);
            (*env)->ReleaseStringUTFChars(env, language, lang);
        }
    }
    if (!r || !r->file) {
        release(r);
        return 0;
    }
    return (jlong)(intptr_t)r;
}

JNIEXPORT void JNICALL JNI(push)(JNIEnv *env, jobject self, jlong handle,
                                  jfloatArray samples, jint count) {
    Recording *r = (Recording *)(intptr_t)handle;
    if (count == 0) {
        tinyasr_file_finish(r->file);
        return;
    }
    if (count < 0 || count > (*env)->GetArrayLength(env, samples)) return;
    jfloat *pcm = (*env)->GetFloatArrayElements(env, samples, NULL);
    if (!pcm) return;
    tinyasr_file_push(r->file, pcm, count);
    (*env)->ReleaseFloatArrayElements(env, samples, pcm, JNI_ABORT);
}

JNIEXPORT jbyteArray JNICALL JNI(next)(JNIEnv *env, jobject self, jlong handle) {
    const char *words = tinyasr_file_next(((Recording *)(intptr_t)handle)->file);
    if (!words) return NULL;
    jsize n = (jsize)strlen(words);
    jbyteArray data = (*env)->NewByteArray(env, n);
    if (data) (*env)->SetByteArrayRegion(env, data, 0, n, (const jbyte *)words);
    return data;
}

JNIEXPORT void JNICALL JNI(end)(JNIEnv *env, jobject self, jlong handle) {
    release((Recording *)(intptr_t)handle);
}

// Dictation: the words appear while the person speaks.
#define LIVE(name) Java_org_twopchat_twopchat_1preview_Dictation_##name

typedef struct {
    tinyasr_models *model;
    tinyasr_session *session;
} Live;

static void live_release(Live *live) {
    if (!live) return;
    tinyasr_session_free(live->session);
    tinyasr_free(live->model);
    free(live);
}

static jbyteArray live_events(JNIEnv *env, const char *events) {
    if (!events) return NULL;
    jsize n = (jsize)strlen(events);
    jbyteArray data = (*env)->NewByteArray(env, n);
    if (data) (*env)->SetByteArrayRegion(env, data, 0, n, (const jbyte *)events);
    return data;
}

JNIEXPORT jlong JNICALL LIVE(begin)(JNIEnv *env, jobject self, jobject assets,
                                    jstring language, jobject buffer) {
    AAssetManager *manager = AAssetManager_fromJava(env, assets);
    if (!manager) return 0;
    AAsset *vad = asset(manager, "asr/silero_vad.onnx");
    AAsset *asr = !buffer ? asset(manager, "asr/en-ru-uk.tzf") : NULL;
    const void *data = buffer ? (*env)->GetDirectBufferAddress(env, buffer)
                              : asr ? AAsset_getBuffer(asr) : NULL;
    jlong size = buffer ? (*env)->GetDirectBufferCapacity(env, buffer)
                        : asr ? AAsset_getLength(asr) : 0;
    char error[512];
    Live *live = calloc(1, sizeof(*live));
    if (live && vad && data && size > 0) {
        live->model = tinyasr_load(data, size, AAsset_getBuffer(vad), AAsset_getLength(vad),
                                   error, sizeof error);
    }
    if (asr) AAsset_close(asr);
    if (vad) AAsset_close(vad);
    if (live && live->model) {
        tinyasr_set_threads(live->model, 2);
        const char *lang = (*env)->GetStringUTFChars(env, language, NULL);
        if (lang) {
            live->session = tinyasr_session_new(live->model, lang, NULL, 0, 0, error, sizeof error);
            (*env)->ReleaseStringUTFChars(env, language, lang);
        }
    }
    if (!live || !live->session) {
        live_release(live);
        return 0;
    }
    return (jlong)(intptr_t)live;
}

// Without samples, the end of the speech.
JNIEXPORT jbyteArray JNICALL LIVE(push)(JNIEnv *env, jobject self, jlong handle,
                                        jfloatArray samples, jint count) {
    tinyasr_session *session = ((Live *)(intptr_t)handle)->session;
    if (count == 0) return live_events(env, tinyasr_session_finish(session));
    if (count < 0 || count > (*env)->GetArrayLength(env, samples)) return NULL;
    jfloat *pcm = (*env)->GetFloatArrayElements(env, samples, NULL);
    if (!pcm) return NULL;
    const char *events = tinyasr_session_push(session, pcm, count);
    (*env)->ReleaseFloatArrayElements(env, samples, pcm, JNI_ABORT);
    return live_events(env, events);
}

JNIEXPORT void JNICALL LIVE(end)(JNIEnv *env, jobject self, jlong handle) {
    live_release((Live *)(intptr_t)handle);
}
