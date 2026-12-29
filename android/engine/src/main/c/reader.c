#include <jni.h>
#include "sanguine.h"

JNIEXPORT jlong JNICALL Java_io_sanguine_engine_NativeReader_create(
        JNIEnv *env, jclass type, jbyteArray path, jbyteArray prefix) {
    jsize path_len = (*env)->GetArrayLength(env, path);
    jsize prefix_len = (*env)->GetArrayLength(env, prefix);
    jbyte *file = (*env)->GetByteArrayElements(env, path, NULL);
    if (!file) return 0;
    jbyte *font = (*env)->GetByteArrayElements(env, prefix, NULL);
    uint64_t handle = 0;
    if (font) {
        handle = sanguine_create((const uint8_t *)file, path_len, (const uint8_t *)font, prefix_len);
        (*env)->ReleaseByteArrayElements(env, prefix, font, JNI_ABORT);
    }
    (*env)->ReleaseByteArrayElements(env, path, file, JNI_ABORT);
    return (jlong)handle;
}

JNIEXPORT jbyteArray JNICALL Java_io_sanguine_engine_NativeReader_exchange(
        JNIEnv *env, jclass type, jlong handle, jbyteArray request) {
    jsize len = (*env)->GetArrayLength(env, request);
    jbyte *input = (*env)->GetByteArrayElements(env, request, NULL);
    if (!input) return NULL;
    uint64_t size = sanguine_request(handle, (const uint8_t *)input, len);
    (*env)->ReleaseByteArrayElements(env, request, input, JNI_ABORT);
    if (!size) return NULL;
    if (size > 16 * 1024 * 1024) {
        jclass error = (*env)->FindClass(env, "java/io/IOException");
        if (error) (*env)->ThrowNew(env, error, "Reader reply exceeds 16 MiB");
        return NULL;
    }

    // The handle owns the last reply. Copy it under the same Java lock, never replay a turn.
    jbyteArray reply = (*env)->NewByteArray(env, (jsize)size);
    if (!reply) return NULL;
    jbyte *output = (*env)->GetByteArrayElements(env, reply, NULL);
    if (!output) return NULL;
    uint64_t copied = sanguine_copy(handle, (uint8_t *)output, size);
    (*env)->ReleaseByteArrayElements(env, reply, output, 0);
    return copied == size ? reply : NULL;
}

JNIEXPORT jboolean JNICALL Java_io_sanguine_engine_NativeReader_destroy(
        JNIEnv *env, jclass type, jlong handle) {
    return sanguine_close(handle) == 1;
}
