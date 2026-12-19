/*
 * Minimal SDL2 application entry point for PySpace's Kivy host.
 *
 * SDLActivity loads this library on the Android application thread and invokes
 * JNI_OnLoad with the app's class loader. Resolve the Kotlin bridge there:
 * FindClass from SDL's native-created application thread may otherwise use a
 * system class loader that cannot see app classes.
 */
#include <jni.h>

#if defined(__GNUC__)
#define PYSPACE_EXPORT __attribute__((visibility("default")))
#else
#define PYSPACE_EXPORT
#endif

static JavaVM *g_vm = NULL;
static jclass g_bridge_class = NULL;
static jmethodID g_run_next = NULL;

PYSPACE_EXPORT jint JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    if (vm == NULL) return JNI_ERR;

    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK || env == NULL) {
        return JNI_ERR;
    }

    /* JNI_OnLoad uses the class loader that loaded this app-owned library. */
    jclass local_bridge = (*env)->FindClass(
            env, "com/codespace/ide/runtime/SdlKivyExecutionBridge");
    if (local_bridge == NULL || (*env)->ExceptionCheck(env)) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        return JNI_ERR;
    }

    jclass global_bridge = (jclass)(*env)->NewGlobalRef(env, local_bridge);
    (*env)->DeleteLocalRef(env, local_bridge);
    if (global_bridge == NULL || (*env)->ExceptionCheck(env)) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        return JNI_ERR;
    }

    jmethodID run_next = (*env)->GetStaticMethodID(env, global_bridge, "runNext", "()Z");
    if (run_next == NULL || (*env)->ExceptionCheck(env)) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        (*env)->DeleteGlobalRef(env, global_bridge);
        return JNI_ERR;
    }

    g_vm = vm;
    g_bridge_class = global_bridge;
    g_run_next = run_next;
    return JNI_VERSION_1_6;
}

PYSPACE_EXPORT void JNI_OnUnload(JavaVM *vm, void *reserved) {
    (void)reserved;
    if (vm == NULL) return;

    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK && env != NULL) {
        if (g_bridge_class != NULL) (*env)->DeleteGlobalRef(env, g_bridge_class);
    }
    g_bridge_class = NULL;
    g_run_next = NULL;
    g_vm = NULL;
}

PYSPACE_EXPORT int SDL_main(int argc, char **argv) {
    (void)argc;
    (void)argv;

    if (g_vm == NULL || g_bridge_class == NULL || g_run_next == NULL) return 10;

    /*
     * Use the JavaVM supplied to JNI_OnLoad instead of depending on an SDL
     * helper symbol that is not exported by the p4a SDL2 shared object.
     */
    JNIEnv *env = NULL;
    jint env_status = (*g_vm)->GetEnv(g_vm, (void **)&env, JNI_VERSION_1_6);
    int attached_here = 0;

    if (env_status == JNI_EDETACHED) {
        if ((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) != JNI_OK || env == NULL) {
            return 11;
        }
        attached_here = 1;
    } else if (env_status != JNI_OK || env == NULL) {
        return 11;
    }

    int result = 0;
    for (;;) {
        jboolean keep_running = (*env)->CallStaticBooleanMethod(env, g_bridge_class, g_run_next);
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionDescribe(env);
            (*env)->ExceptionClear(env);
            result = 12;
            break;
        }
        if (keep_running != JNI_TRUE) break;
    }

    if (attached_here && (*g_vm)->DetachCurrentThread(g_vm) != JNI_OK && result == 0) {
        result = 13;
    }
    return result;
}
