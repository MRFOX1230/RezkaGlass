#ifndef MPV_BRIDGE_H
#define MPV_BRIDGE_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Exact ABI-compatible subset of libmpv <mpv/client.h>, <mpv/render.h>, <mpv/render_gl.h> */
typedef struct mpv_handle mpv_handle;
typedef struct mpv_render_context mpv_render_context;

typedef enum mpv_error {
    MPV_ERROR_SUCCESS              = 0,
    MPV_ERROR_EVENT_QUEUE_FULL     = -1,
    MPV_ERROR_NOMEM                = -2,
    MPV_ERROR_UNINITIALIZED        = -3,
    MPV_ERROR_INVALID_PARAMETER    = -4,
    MPV_ERROR_OPTION_NOT_FOUND     = -5,
    MPV_ERROR_OPTION_FORMAT        = -6,
    MPV_ERROR_OPTION_ERROR         = -7,
    MPV_ERROR_PROPERTY_NOT_FOUND   = -8,
    MPV_ERROR_PROPERTY_FORMAT      = -9,
    MPV_ERROR_PROPERTY_UNAVAILABLE = -10,
    MPV_ERROR_PROPERTY_ERROR       = -11,
    MPV_ERROR_COMMAND              = -12,
    MPV_ERROR_LOADING_FAILED       = -13,
    MPV_ERROR_AO_INIT_FAILED       = -14,
    MPV_ERROR_VO_INIT_FAILED       = -15,
    MPV_ERROR_NOTHING_TO_PLAY      = -16,
    MPV_ERROR_UNKNOWN_FORMAT       = -17,
    MPV_ERROR_UNSUPPORTED          = -18,
    MPV_ERROR_NOT_IMPLEMENTED      = -19,
    MPV_ERROR_GENERIC              = -20
} mpv_error;

typedef enum mpv_format {
    MPV_FORMAT_NONE       = 0,
    MPV_FORMAT_STRING     = 1,
    MPV_FORMAT_OSD_STRING = 2,
    MPV_FORMAT_FLAG       = 3,
    MPV_FORMAT_INT64      = 4,
    MPV_FORMAT_DOUBLE     = 5,
    MPV_FORMAT_NODE       = 6,
    MPV_FORMAT_NODE_ARRAY = 7,
    MPV_FORMAT_NODE_MAP   = 8,
    MPV_FORMAT_BYTE_ARRAY = 9
} mpv_format;

typedef enum mpv_event_id {
    MPV_EVENT_NONE               = 0,
    MPV_EVENT_SHUTDOWN           = 1,
    MPV_EVENT_LOG_MESSAGE        = 2,
    MPV_EVENT_GET_PROPERTY_REPLY = 3,
    MPV_EVENT_SET_PROPERTY_REPLY = 4,
    MPV_EVENT_COMMAND_REPLY      = 5,
    MPV_EVENT_START_FILE         = 6,
    MPV_EVENT_END_FILE           = 7,
    MPV_EVENT_FILE_LOADED        = 8,
    MPV_EVENT_IDLE               = 11,
    MPV_EVENT_TICK               = 14,
    MPV_EVENT_CLIENT_MESSAGE     = 16,
    MPV_EVENT_VIDEO_RECONFIG     = 17,
    MPV_EVENT_AUDIO_RECONFIG     = 18,
    MPV_EVENT_SEEK               = 20,
    MPV_EVENT_PLAYBACK_RESTART   = 21,
    MPV_EVENT_PROPERTY_CHANGE    = 22,
    MPV_EVENT_QUEUE_OVERFLOW     = 24,
    MPV_EVENT_HOOK               = 25
} mpv_event_id;

typedef struct mpv_event_property {
    const char *name;
    mpv_format format;
    void *data;
} mpv_event_property;

typedef struct mpv_event_log_message {
    const char *prefix;
    const char *level;
    const char *text;
    int log_level;
} mpv_event_log_message;

typedef struct mpv_event_end_file {
    int reason;
    int error;
    int64_t playlist_entry_id;
    int64_t playlist_insert_id;
    int playlist_insert_num_entries;
} mpv_event_end_file;

typedef struct mpv_event {
    mpv_event_id event_id;
    int error;
    uint64_t reply_userdata;
    void *data;
} mpv_event;

/* Render API (<mpv/render.h> & <mpv/render_gl.h>) */
typedef enum mpv_render_param_type {
    MPV_RENDER_PARAM_INVALID               = 0,
    MPV_RENDER_PARAM_API_TYPE              = 1,
    MPV_RENDER_PARAM_OPENGL_INIT_PARAMS    = 2,
    MPV_RENDER_PARAM_OPENGL_FBO            = 3,
    MPV_RENDER_PARAM_FLIP_Y                = 4,
    MPV_RENDER_PARAM_DEPTH                 = 5,
    MPV_RENDER_PARAM_ICC_PROFILE           = 6,
    MPV_RENDER_PARAM_AMBIENT_LIGHT         = 7,
    MPV_RENDER_PARAM_X11_DISPLAY           = 8,
    MPV_RENDER_PARAM_WL_DISPLAY            = 9,
    MPV_RENDER_PARAM_ADVANCED_CONTROL      = 10,
    MPV_RENDER_PARAM_NEXT_FRAME_INFO       = 11,
    MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME = 12,
    MPV_RENDER_PARAM_SKIP_RENDERING        = 13
} mpv_render_param_type;

typedef struct mpv_render_param {
    mpv_render_param_type type;
    void *data;
} mpv_render_param;

typedef struct mpv_opengl_init_params {
    void *(*get_proc_address)(void *ctx, const char *name);
    void *get_proc_address_ctx;
} mpv_opengl_init_params;

typedef struct mpv_opengl_fbo {
    int fbo;
    int w;
    int h;
    int internal_format;
} mpv_opengl_fbo;

typedef void (*mpv_render_update_fn)(void *cb_ctx);

#define REZKA_MPV_RENDER_UPDATE_FRAME (1ULL << 0)

/* Dynamic loader lifecycle */
bool rezka_mpv_load(const char *custom_path);
bool rezka_mpv_is_loaded(void);
const char *rezka_mpv_loaded_path(void);
const char *rezka_mpv_last_error(void);

/* Bridged libmpv core API calls */
mpv_handle *rezka_mpv_create(void);
int rezka_mpv_initialize(mpv_handle *ctx);
void rezka_mpv_terminate_destroy(mpv_handle *ctx);
void rezka_mpv_wakeup(mpv_handle *ctx);
int rezka_mpv_request_log_messages(mpv_handle *ctx, const char *min_level);

int rezka_mpv_set_option(mpv_handle *ctx, const char *name, mpv_format format, void *data);
int rezka_mpv_set_option_string(mpv_handle *ctx, const char *name, const char *data);

int rezka_mpv_set_property(mpv_handle *ctx, const char *name, mpv_format format, void *data);
int rezka_mpv_set_property_string(mpv_handle *ctx, const char *name, const char *data);
int rezka_mpv_set_property_async(mpv_handle *ctx, uint64_t reply_userdata, const char *name, mpv_format format, void *data);
int rezka_mpv_set_property_string_async(mpv_handle *ctx, uint64_t reply_userdata, const char *name, const char *data);

int rezka_mpv_get_property(mpv_handle *ctx, const char *name, mpv_format format, void *data);
char *rezka_mpv_get_property_string(mpv_handle *ctx, const char *name);
void rezka_mpv_free(void *data);

int rezka_mpv_observe_property(mpv_handle *mpv, uint64_t reply_userdata, const char *name, mpv_format format);
int rezka_mpv_command(mpv_handle *ctx, const char **args);
int rezka_mpv_command_string(mpv_handle *ctx, const char *args);
int rezka_mpv_command_async(mpv_handle *ctx, uint64_t reply_userdata, const char **args);

mpv_event *rezka_mpv_wait_event(mpv_handle *ctx, double timeout);
const char *rezka_mpv_error_string(int error);

/* Bridged libmpv OpenGL Render Context calls */
int rezka_mpv_render_create_gl(mpv_handle *mpv, mpv_render_context **out_ctx);
void rezka_mpv_render_set_update_callback(mpv_render_context *ctx, mpv_render_update_fn callback, void *cb_ctx);
uint64_t rezka_mpv_render_update(mpv_render_context *ctx);
int rezka_mpv_render_draw_gl(mpv_render_context *ctx, int fbo, int width, int height);
int rezka_mpv_render_skip(mpv_render_context *ctx);
void rezka_mpv_render_report_swap(mpv_render_context *ctx);
void rezka_mpv_render_free(mpv_render_context *ctx);

#ifdef __cplusplus
}
#endif

#endif /* MPV_BRIDGE_H */
