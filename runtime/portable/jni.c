// Use UTF-8 bytes, not modified UTF-8, for JSON and paths with supplementary characters.
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "custos.h"

static char *copy_bytes(JNIEnv *env, jbyteArray input) {
    if (input == NULL) return NULL;
    jsize size = (*env)->GetArrayLength(env, input);
    char *copy = malloc((size_t)size + 1);
    if (copy) {
        (*env)->GetByteArrayRegion(env, input, 0, size, (jbyte *)copy);
        if ((*env)->ExceptionCheck(env) || memchr(copy, 0, (size_t)size)) {
            free(copy);
            return NULL;
        }
        copy[size] = 0;
    }
    return copy;
}

JNIEXPORT jbyteArray JNICALL Java_com_bernic_custos_Core_invoke(
        JNIEnv *env, jobject receiver, jbyteArray library, jbyteArray request) {
    (void)receiver;
    char *path = copy_bytes(env, library);
    char *body = path ? copy_bytes(env, request) : NULL;
    char *result = body ? custos_request(path, body) : NULL;
    free(path);
    free(body);
    if (!result) return NULL;
    size_t length = strlen(result);
    jbyteArray value = length <= 0x7fffffff ? (*env)->NewByteArray(env, (jsize)length) : NULL;
    if (value) (*env)->SetByteArrayRegion(env, value, 0, (jsize)length, (const jbyte *)result);
    custos_free(result);
    return value;
}

// Set the environment in the same ABI as LuaJIT, including on NativeBridge.
JNIEXPORT jboolean JNICALL Java_com_bernic_custos_PlayActivity_setGameEnv(
        JNIEnv *env, jobject receiver, jbyteArray key, jbyteArray value) {
    (void)receiver;
    char *name = copy_bytes(env, key);
    char *text = name ? copy_bytes(env, value) : NULL;
    int ok = text && setenv(name, text, 1) == 0;
    free(text);
    free(name);
    return ok ? JNI_TRUE : JNI_FALSE;
}
