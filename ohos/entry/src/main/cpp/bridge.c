#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <napi/native_api.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

extern char *flow_invoke(const char *input);
extern void flow_free(char *result);
extern int32_t flow_control(int32_t command, const char *epoch, int32_t fd);

typedef struct {
    char *(*invoke)(const char *);
    void (*release)(char *);
    int32_t (*control)(int32_t, const char *, int32_t);
} Kernel;

static const Kernel bundled = {flow_invoke, flow_free, flow_control};
static _Atomic(const Kernel *) selected = &bundled;

#ifdef FL_DUAL
#include <dlfcn.h>
#include <pthread.h>
static Kernel alternate;
static _Atomic(const Kernel *) available_alternate;
static pthread_once_t loaded = PTHREAD_ONCE_INIT;
static void load_alternate(void) {
    void *handle = dlopen("libflcandidate.so", RTLD_NOW | RTLD_LOCAL);
    if (!handle) return;
    Kernel api = {dlsym(handle, "flow_invoke"), dlsym(handle, "flow_free"), dlsym(handle, "flow_control")};
    if (!api.invoke || !api.release || !api.control) {
        dlclose(handle);
        return;
    }
    alternate = api;
    atomic_store(&available_alternate, &alternate);
}
#endif

static const Kernel *resolve_kernel(bool candidate, bool load) {
#ifdef FL_DUAL
    if (candidate) {
        if (load) pthread_once(&loaded, load_alternate);
        return atomic_load(&available_alternate);
    }
    return &bundled;
#elif defined(FL_CANDIDATE_ONLY)
    (void)load;
    return candidate ? &bundled : NULL;
#else
    (void)load;
    return candidate ? NULL : &bundled;
#endif
}

typedef struct {
    atomic_uint refs;
    atomic_bool closing;
} Bridge;

typedef struct {
    Bridge *bridge;
    const Kernel *kernel;
    bool candidate;
    bool prepare;
    atomic_uint *lane;
    napi_deferred promise;
    napi_async_work work;
    char *input;
    char *output;
} Job;

static atomic_uint small, large;

static void release_bridge(Bridge *bridge) {
    if (atomic_fetch_sub(&bridge->refs, 1) == 1) free(bridge);
}

static void closing(void *data) {
    Bridge *bridge = data;
    atomic_store(&bridge->closing, true);
    release_bridge(bridge);
}

static void release_payload(Job *job) {
    if (job->output) job->kernel->release(job->output);
    job->output = NULL;
    free(job->input);
    job->input = NULL;
    if (job->lane) atomic_fetch_sub(job->lane, 1);
    job->lane = NULL;
}

static void release(napi_env env, Job *job) {
    release_payload(job);
    if (job->work && env && !atomic_load(&job->bridge->closing)) {
        if (napi_delete_async_work(env, job->work) != napi_ok) job->work = NULL;
    }
    release_bridge(job->bridge);
    free(job);
}

static void execute(napi_env env, void *data) {
    (void)env;
    Job *job = data;
    if (atomic_load(&job->bridge->closing)) return;
    if (!job->kernel) job->kernel = resolve_kernel(job->candidate, true);
    if (!job->prepare && job->kernel && !atomic_load(&job->bridge->closing)) {
        job->output = job->kernel->invoke(job->input);
    }
    free(job->input);
    job->input = NULL;
}

static void complete(napi_env env, napi_status status, void *data) {
    Job *job = data;
    if (env && !atomic_load(&job->bridge->closing)) {
        napi_value value;
        const char *text = status == napi_ok && job->output ? job->output : "{\"ok\":false,\"code\":\"worker\"}";
        napi_status copied = job->prepare
            ? napi_get_boolean(env, status == napi_ok && job->kernel != NULL, &value)
            : napi_create_string_utf8(env, text, NAPI_AUTO_LENGTH, &value);
        release_payload(job);
        if (copied != napi_ok || napi_resolve_deferred(env, job->promise, value) != napi_ok) {
            if (napi_get_undefined(env, &value) == napi_ok &&
                napi_reject_deferred(env, job->promise, value) != napi_ok) {
                (void)napi_throw_error(env, NULL, "worker");
            }
        }
    }
    release(env, job);
}

static napi_value fail(napi_env env, const char *code) {
    (void)napi_throw_error(env, NULL, code);
    return NULL;
}

static napi_value kernel(napi_env env, napi_callback_info info) {
    size_t count = 2;
    napi_value args[2], value;
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok || count > 1) return fail(env, "input");
    if (count) {
        bool candidate;
        if (napi_get_value_bool(env, args[0], &candidate) != napi_ok) return fail(env, "input");
        const Kernel *next = resolve_kernel(candidate, false);
        if (!next) return fail(env, "kernel");
        atomic_store(&selected, next);
    }
#ifdef FL_DUAL
    int mode = atomic_load(&selected) == &bundled ? 2 : 3;
#elif defined(FL_CANDIDATE_ONLY)
    int mode = 1;
#else
    int mode = 0;
#endif
    if (napi_create_int32(env, mode, &value) != napi_ok) return fail(env, "worker");
    return value;
}

typedef enum { INVOKE, PROBE, PREPARE_CANDIDATE } RequestKind;

static napi_value submit(napi_env env, napi_callback_info info, RequestKind kind) {
    bool preview = kind == PROBE;
    bool prepare = kind == PREPARE_CANDIDATE;
    size_t count = 3, len = 0, copied = 0;
    napi_value args[3], promise, label;
    bool candidate = prepare;
    void *data = NULL;
    if (napi_get_cb_info(env, info, &count, args, NULL, &data) != napi_ok || count != (prepare ? 0u : preview ? 2u : 1u) || !data ||
        (preview && napi_get_value_bool(env, args[1], &candidate) != napi_ok) ||
        (!prepare && napi_get_value_string_utf8(env, args[0], NULL, 0, &len) != napi_ok)) return fail(env, "input");
    if (len > 20 * 1024 * 1024) return fail(env, "size");
    Bridge *bridge = data;
    if (atomic_load(&bridge->closing)) return fail(env, "worker");
    Job *job = calloc(1, sizeof *job);
    if (!job) return fail(env, "worker");
    job->bridge = bridge;
    job->kernel = preview || prepare ? NULL : atomic_load(&selected);
    job->candidate = candidate;
    job->prepare = prepare;
    atomic_fetch_add(&bridge->refs, 1);
    bool bulk = len > 64 * 1024;
    job->lane = bulk ? &large : &small;
    if (atomic_fetch_add(job->lane, 1) >= (bulk ? 1u : 16u)) {
        release(env, job);
        return fail(env, "busy");
    }
    if ((!prepare && (!(job->input = malloc(len + 1)) ||
        napi_get_value_string_utf8(env, args[0], job->input, len + 1, &copied) != napi_ok || copied != len ||
        memchr(job->input, 0, len))) ||
        napi_create_string_utf8(env, "FlClash", NAPI_AUTO_LENGTH, &label) != napi_ok ||
        napi_create_async_work(env, NULL, label, execute, complete, job, &job->work) != napi_ok ||
        napi_create_promise(env, &job->promise, &promise) != napi_ok) {
        release(env, job);
        return fail(env, "worker");
    }
    // A rejected queue never calls complete. Settle its already-created deferred
    // on this thread and release the unqueued work through the same path.
    napi_status queued = napi_queue_async_work(env, job->work);
    if (queued != napi_ok) complete(env, queued, job);
    return promise;
}

static napi_value invoke(napi_env env, napi_callback_info info) { return submit(env, info, INVOKE); }
static napi_value probe(napi_env env, napi_callback_info info) { return submit(env, info, PROBE); }

static napi_value prepare_candidate(napi_env env, napi_callback_info info) {
    return submit(env, info, PREPARE_CANDIDATE);
}

static napi_value control(napi_env env, napi_callback_info info) {
    size_t count = 3, len = 0;
    napi_value args[3], value;
    void *data = NULL;
    char epoch[34];
    if (napi_get_cb_info(env, info, &count, args, NULL, &data) != napi_ok || !data ||
        count != ((intptr_t)data == 2 ? 2u : 1u) ||
        napi_get_value_string_utf8(env, args[0], NULL, 0, &len) != napi_ok || len != 32 ||
        napi_get_value_string_utf8(env, args[0], epoch, sizeof epoch, &len) != napi_ok ||
        len != 32 || memchr(epoch, 0, len)) return fail(env, "input");
    double fd = -1;
    if (count == 2 && (napi_get_value_double(env, args[1], &fd) != napi_ok ||
        !(fd >= 0 && fd <= INT_MAX) || fd != (int)fd)) return fail(env, "fd");
    const int32_t result = atomic_load(&selected)->control((int32_t)(intptr_t)data, epoch, (int32_t)fd);
    if (napi_create_int32(env, result, &value) != napi_ok) return fail(env, "worker");
    return value;
}

static bool same_app_stream(int fd) {
#if defined(SO_PEERCRED) && (defined(__OHOS__) || defined(__linux__))
    struct sockaddr_storage local, remote;
    socklen_t local_size = sizeof local, remote_size = sizeof remote;
    if (getsockname(fd, (struct sockaddr *)&local, &local_size) != 0 ||
        local_size < sizeof(sa_family_t) || local.ss_family != AF_UNIX ||
        getpeername(fd, (struct sockaddr *)&remote, &remote_size) != 0 ||
        remote_size < sizeof(sa_family_t) || remote.ss_family != AF_UNIX) return false;
    int type = 0;
    socklen_t type_size = sizeof type;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &type_size) != 0 ||
        type_size != sizeof type || type != SOCK_STREAM) return false;
    struct ucred peer = {0};
    socklen_t size = sizeof peer;
    return getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0 &&
        size == sizeof peer && peer.pid > 0 && peer.uid != (uid_t)-1 &&
        peer.uid == getuid() && peer.uid == geteuid();
#else
    (void)fd;
    return false;
#endif
}

static napi_value own_socket_peer(napi_env env, napi_callback_info info) {
    size_t count = 2;
    napi_value args[2], result;
    double fd = -1;
    bool ok = napi_get_cb_info(env, info, &count, args, NULL, NULL) == napi_ok && count == 1 &&
        napi_get_value_double(env, args[0], &fd) == napi_ok && fd >= 0 && fd <= INT_MAX &&
        fd == (int)fd && same_app_stream((int)fd);
    if (napi_get_boolean(env, ok, &result) != napi_ok) return fail(env, "worker");
    return result;
}

static napi_value init(napi_env env, napi_value exports) {
    Bridge *bridge = calloc(1, sizeof *bridge);
    if (!bridge) return fail(env, "worker");
    atomic_init(&bridge->refs, 1);
    atomic_init(&bridge->closing, false);
    if (napi_add_env_cleanup_hook(env, closing, bridge) != napi_ok) {
        free(bridge);
        return fail(env, "worker");
    }
    napi_property_descriptor methods[] = {
        {"kernel", NULL, kernel, NULL, NULL, NULL, napi_default, NULL},
        {"prepareCandidate", NULL, prepare_candidate, NULL, NULL, NULL, napi_default, bridge},
        {"probe", NULL, probe, NULL, NULL, NULL, napi_default, bridge},
        {"invoke", NULL, invoke, NULL, NULL, NULL, napi_default, bridge},
        {"reserveSession", NULL, control, NULL, NULL, NULL, napi_default, (void *)1},
        {"stageTunnel", NULL, control, NULL, NULL, NULL, napi_default, (void *)2},
        {"signalStop", NULL, control, NULL, NULL, NULL, napi_default, (void *)3},
        {"resourceState", NULL, control, NULL, NULL, NULL, napi_default, (void *)4},
        {"releasePage", NULL, control, NULL, NULL, NULL, napi_default, (void *)5},
        {"ownSocketPeer", NULL, own_socket_peer, NULL, NULL, NULL, napi_default, NULL}
    };
    if (napi_define_properties(env, exports, sizeof methods / sizeof methods[0], methods) != napi_ok) {
        return fail(env, "worker");
    }
    return exports;
}
static napi_module module = {.nm_version=1, .nm_register_func=init, .nm_modname="flclash"};
__attribute__((constructor)) static void register_module(void) { napi_module_register(&module); }
