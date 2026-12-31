#include "mpv_bridge.h"

#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

typedef mpv_handle *(*fn_mpv_create)(void);
typedef int (*fn_mpv_initialize)(mpv_handle *);
typedef void (*fn_mpv_terminate_destroy)(mpv_handle *);
typedef void (*fn_mpv_wakeup)(mpv_handle *);
typedef int (*fn_mpv_request_log_messages)(mpv_handle *, const char *);
typedef int (*fn_mpv_set_option)(mpv_handle *, const char *, mpv_format, void *);
typedef int (*fn_mpv_set_option_string)(mpv_handle *, const char *, const char *);
typedef int (*fn_mpv_set_property)(mpv_handle *, const char *, mpv_format, void *);
typedef int (*fn_mpv_set_property_string)(mpv_handle *, const char *, const char *);
typedef int (*fn_mpv_set_property_async)(mpv_handle *, uint64_t, const char *, mpv_format, void *);
typedef int (*fn_mpv_get_property)(mpv_handle *, const char *, mpv_format, void *);
typedef char *(*fn_mpv_get_property_string)(mpv_handle *, const char *);
typedef void (*fn_mpv_free)(void *);
typedef int (*fn_mpv_observe_property)(mpv_handle *, uint64_t, const char *, mpv_format);
typedef int (*fn_mpv_command)(mpv_handle *, const char **);
typedef int (*fn_mpv_command_string)(mpv_handle *, const char *);
typedef int (*fn_mpv_command_async)(mpv_handle *, uint64_t, const char **);
typedef mpv_event *(*fn_mpv_wait_event)(mpv_handle *, double);
typedef const char *(*fn_mpv_error_string)(int);

/* Render API function pointers */
typedef int (*fn_mpv_render_context_create)(mpv_render_context **, mpv_handle *, mpv_render_param *);
typedef void (*fn_mpv_render_context_set_update_callback)(mpv_render_context *, mpv_render_update_fn, void *);
typedef uint64_t (*fn_mpv_render_context_update)(mpv_render_context *);
typedef int (*fn_mpv_render_context_render)(mpv_render_context *, mpv_render_param *);
typedef void (*fn_mpv_render_context_report_swap)(mpv_render_context *);
typedef void (*fn_mpv_render_context_free)(mpv_render_context *);

static struct {
    void *handle;
    void *gl_framework;
    char loaded_path[512];
    char last_error[512];

    fn_mpv_create create;
    fn_mpv_initialize initialize;
    fn_mpv_terminate_destroy terminate_destroy;
    fn_mpv_wakeup wakeup;
    fn_mpv_request_log_messages request_log_messages;
    fn_mpv_set_option set_option;
    fn_mpv_set_option_string set_option_string;
    fn_mpv_set_property set_property;
    fn_mpv_set_property_string set_property_string;
    fn_mpv_set_property_async set_property_async;
    fn_mpv_get_property get_property;
    fn_mpv_get_property_string get_property_string;
    fn_mpv_free free_fn;
    fn_mpv_observe_property observe_property;
    fn_mpv_command command;
    fn_mpv_command_string command_string;
    fn_mpv_command_async command_async;
    fn_mpv_wait_event wait_event;
    fn_mpv_error_string error_string;

    fn_mpv_render_context_create render_context_create;
    fn_mpv_render_context_set_update_callback render_context_set_update_callback;
    fn_mpv_render_context_update render_context_update;
    fn_mpv_render_context_render render_context_render;
    fn_mpv_render_context_report_swap render_context_report_swap;
    fn_mpv_render_context_free render_context_free;
} g_mpv = {0};

static bool load_symbols(void *h) {
#define LOAD_SYM(field, sym)                                            \
    do {                                                                \
        g_mpv.field = (fn_##sym)dlsym(h, #sym);                         \
        if (!g_mpv.field) {                                             \
            snprintf(g_mpv.last_error, sizeof(g_mpv.last_error),        \
                     "Missing symbol %s in libmpv", #sym);              \
            return false;                                               \
        }                                                               \
    } while (0)

    LOAD_SYM(create, mpv_create);
    LOAD_SYM(initialize, mpv_initialize);
    LOAD_SYM(terminate_destroy, mpv_terminate_destroy);
    LOAD_SYM(wakeup, mpv_wakeup);
    LOAD_SYM(request_log_messages, mpv_request_log_messages);
    LOAD_SYM(set_option, mpv_set_option);
    LOAD_SYM(set_option_string, mpv_set_option_string);
    LOAD_SYM(set_property, mpv_set_property);
    LOAD_SYM(set_property_string, mpv_set_property_string);
    LOAD_SYM(set_property_async, mpv_set_property_async);
    LOAD_SYM(get_property, mpv_get_property);
    LOAD_SYM(get_property_string, mpv_get_property_string);
    LOAD_SYM(free_fn, mpv_free);
    LOAD_SYM(observe_property, mpv_observe_property);
    LOAD_SYM(command, mpv_command);
    LOAD_SYM(command_string, mpv_command_string);
    LOAD_SYM(command_async, mpv_command_async);
    LOAD_SYM(wait_event, mpv_wait_event);
    LOAD_SYM(error_string, mpv_error_string);

    LOAD_SYM(render_context_create, mpv_render_context_create);
    LOAD_SYM(render_context_set_update_callback, mpv_render_context_set_update_callback);
    LOAD_SYM(render_context_update, mpv_render_context_update);
    LOAD_SYM(render_context_render, mpv_render_context_render);
    LOAD_SYM(render_context_report_swap, mpv_render_context_report_swap);
    LOAD_SYM(render_context_free, mpv_render_context_free);
#undef LOAD_SYM
    return true;
}

bool rezka_mpv_load(const char *custom_path) {
    if (g_mpv.handle != NULL) {
        return true;
    }

    if (g_mpv.gl_framework == NULL) {
        g_mpv.gl_framework = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY | RTLD_LOCAL);
    }

    const char *candidates[10];
    int count = 0;

    if (custom_path && custom_path[0] != '\0') {
        candidates[count++] = custom_path;
    }
    candidates[count++] = "/opt/homebrew/opt/mpv/lib/libmpv.2.dylib";
    candidates[count++] = "/opt/homebrew/lib/libmpv.2.dylib";
    candidates[count++] = "/opt/homebrew/lib/libmpv.dylib";
    candidates[count++] = "/usr/local/opt/mpv/lib/libmpv.2.dylib";
    candidates[count++] = "/usr/local/lib/libmpv.2.dylib";
    candidates[count++] = "/usr/local/lib/libmpv.dylib";
    candidates[count++] = "@rpath/libmpv.2.dylib";
    candidates[count++] = "libmpv.2.dylib";
    candidates[count++] = "libmpv.dylib";

    for (int i = 0; i < count; i++) {
        void *h = dlopen(candidates[i], RTLD_NOW | RTLD_LOCAL);
        if (h != NULL) {
            if (load_symbols(h)) {
                g_mpv.handle = h;
                snprintf(g_mpv.loaded_path, sizeof(g_mpv.loaded_path), "%s", candidates[i]);
                g_mpv.last_error[0] = '\0';
                return true;
            }
            dlclose(h);
        }
    }

    const char *err = dlerror();
    snprintf(g_mpv.last_error, sizeof(g_mpv.last_error),
             "Could not locate libmpv. Install via `brew install mpv`. (%s)",
             err ? err : "not found");
    return false;
}

bool rezka_mpv_is_loaded(void) {
    return g_mpv.handle != NULL;
}

const char *rezka_mpv_loaded_path(void) {
    return g_mpv.loaded_path;
}

const char *rezka_mpv_last_error(void) {
    return g_mpv.last_error;
}

mpv_handle *rezka_mpv_create(void) {
    return g_mpv.create ? g_mpv.create() : NULL;
}

int rezka_mpv_initialize(mpv_handle *ctx) {
    return g_mpv.initialize ? g_mpv.initialize(ctx) : MPV_ERROR_UNINITIALIZED;
}

void rezka_mpv_terminate_destroy(mpv_handle *ctx) {
    if (g_mpv.terminate_destroy && ctx) {
        g_mpv.terminate_destroy(ctx);
    }
}

void rezka_mpv_wakeup(mpv_handle *ctx) {
    if (g_mpv.wakeup && ctx) {
        g_mpv.wakeup(ctx);
    }
}

int rezka_mpv_request_log_messages(mpv_handle *ctx, const char *min_level) {
    return (g_mpv.request_log_messages && ctx)
        ? g_mpv.request_log_messages(ctx, min_level)
        : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_set_option(mpv_handle *ctx, const char *name, mpv_format format, void *data) {
    return g_mpv.set_option ? g_mpv.set_option(ctx, name, format, data) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_set_option_string(mpv_handle *ctx, const char *name, const char *data) {
    return g_mpv.set_option_string ? g_mpv.set_option_string(ctx, name, data) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_set_property(mpv_handle *ctx, const char *name, mpv_format format, void *data) {
    return g_mpv.set_property ? g_mpv.set_property(ctx, name, format, data) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_set_property_string(mpv_handle *ctx, const char *name, const char *data) {
    return g_mpv.set_property_string ? g_mpv.set_property_string(ctx, name, data) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_set_property_async(mpv_handle *ctx, uint64_t reply_userdata, const char *name, mpv_format format, void *data) {
    return (g_mpv.set_property_async && ctx)
        ? g_mpv.set_property_async(ctx, reply_userdata, name, format, data)
        : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_set_property_string_async(mpv_handle *ctx, uint64_t reply_userdata, const char *name, const char *data) {
    if (!g_mpv.set_property_async || !ctx) {
        return MPV_ERROR_UNINITIALIZED;
    }
    const char *str = data ? data : "";
    return g_mpv.set_property_async(ctx, reply_userdata, name, MPV_FORMAT_STRING, &str);
}

int rezka_mpv_get_property(mpv_handle *ctx, const char *name, mpv_format format, void *data) {
    return g_mpv.get_property ? g_mpv.get_property(ctx, name, format, data) : MPV_ERROR_UNINITIALIZED;
}

char *rezka_mpv_get_property_string(mpv_handle *ctx, const char *name) {
    return g_mpv.get_property_string ? g_mpv.get_property_string(ctx, name) : NULL;
}

void rezka_mpv_free(void *data) {
    if (g_mpv.free_fn && data) {
        g_mpv.free_fn(data);
    }
}

int rezka_mpv_observe_property(mpv_handle *mpv, uint64_t reply_userdata, const char *name, mpv_format format) {
    return g_mpv.observe_property ? g_mpv.observe_property(mpv, reply_userdata, name, format) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_command(mpv_handle *ctx, const char **args) {
    return g_mpv.command ? g_mpv.command(ctx, args) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_command_string(mpv_handle *ctx, const char *args) {
    return g_mpv.command_string ? g_mpv.command_string(ctx, args) : MPV_ERROR_UNINITIALIZED;
}

int rezka_mpv_command_async(mpv_handle *ctx, uint64_t reply_userdata, const char **args) {
    return g_mpv.command_async ? g_mpv.command_async(ctx, reply_userdata, args) : MPV_ERROR_UNINITIALIZED;
}

mpv_event *rezka_mpv_wait_event(mpv_handle *ctx, double timeout) {
    return g_mpv.wait_event ? g_mpv.wait_event(ctx, timeout) : NULL;
}

const char *rezka_mpv_error_string(int error) {
    return g_mpv.error_string ? g_mpv.error_string(error) : "libmpv not loaded";
}

/* OpenGL Render Context helpers */
static void *rezka_get_gl_proc(void *ctx, const char *name) {
    (void)ctx;
    if (g_mpv.gl_framework != NULL) {
        void *sym = dlsym(g_mpv.gl_framework, name);
        if (sym != NULL) {
            return sym;
        }
    }
    return dlsym(RTLD_DEFAULT, name);
}

int rezka_mpv_render_create_gl(mpv_handle *mpv, mpv_render_context **out_ctx) {
    if (!g_mpv.render_context_create || !mpv || !out_ctx) {
        return MPV_ERROR_UNINITIALIZED;
    }

    mpv_opengl_init_params gl_init = {
        .get_proc_address = rezka_get_gl_proc,
        .get_proc_address_ctx = NULL
    };
    int advanced = 0;
    char api_type[] = "opengl";

    mpv_render_param params[] = {
        { MPV_RENDER_PARAM_API_TYPE, api_type },
        { MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init },
        { MPV_RENDER_PARAM_ADVANCED_CONTROL, &advanced },
        { MPV_RENDER_PARAM_INVALID, NULL }
    };

    return g_mpv.render_context_create(out_ctx, mpv, params);
}

void rezka_mpv_render_set_update_callback(mpv_render_context *ctx, mpv_render_update_fn callback, void *cb_ctx) {
    if (g_mpv.render_context_set_update_callback && ctx) {
        g_mpv.render_context_set_update_callback(ctx, callback, cb_ctx);
    }
}

uint64_t rezka_mpv_render_update(mpv_render_context *ctx) {
    return (g_mpv.render_context_update && ctx) ? g_mpv.render_context_update(ctx) : 0;
}

int rezka_mpv_render_draw_gl(mpv_render_context *ctx, int fbo, int width, int height) {
    if (!g_mpv.render_context_render || !ctx) {
        return MPV_ERROR_UNINITIALIZED;
    }

    mpv_opengl_fbo fbo_param = {
        .fbo = fbo,
        .w = width,
        .h = height,
        .internal_format = 0
    };
    int flip_y = 1;
    int block_for_target = 0;

    mpv_render_param params[] = {
        { MPV_RENDER_PARAM_OPENGL_FBO, &fbo_param },
        { MPV_RENDER_PARAM_FLIP_Y, &flip_y },
        { MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block_for_target },
        { MPV_RENDER_PARAM_INVALID, NULL }
    };

    return g_mpv.render_context_render(ctx, params);
}

int rezka_mpv_render_skip(mpv_render_context *ctx) {
    if (!g_mpv.render_context_render || !ctx) {
        return MPV_ERROR_UNINITIALIZED;
    }
    int skip = 1;
    int block_for_target = 0;
    mpv_render_param params[] = {
        { MPV_RENDER_PARAM_SKIP_RENDERING, &skip },
        { MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block_for_target },
        { MPV_RENDER_PARAM_INVALID, NULL }
    };
    return g_mpv.render_context_render(ctx, params);
}

void rezka_mpv_render_report_swap(mpv_render_context *ctx) {
    if (g_mpv.render_context_report_swap && ctx) {
        g_mpv.render_context_report_swap(ctx);
    }
}

void rezka_mpv_render_free(mpv_render_context *ctx) {
    if (g_mpv.render_context_free && ctx) {
        g_mpv.render_context_free(ctx);
    }
}
