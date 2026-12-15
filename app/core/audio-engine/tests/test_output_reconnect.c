// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/* 用 null 后端和可拔插的枚举表运行真实设备生命周期，不访问宿主音响。 */
#define audio_output_context_open mock_open
#define audio_output_collect_ex mock_collect
#define audio_output_pin_runtime_modules mock_pin
#include "../src/player.c"

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "failed: %s\n", #x); return 1; } } while (0)

static int connected = 1;
static int warnings;
int mock_open(ma_context *ctx)
{
    ma_backend backend = ma_backend_null;
    return ma_context_init(&backend, 1, NULL, ctx);
}

void mock_pin(void) {}

int mock_collect(ma_context *ctx, audio_output_entry **out, int light)
{
    (void)ctx; (void)light;
    *out = NULL;
    if (!connected) return 0;
    *out = calloc(1, sizeof(**out));
    strcpy((*out)->info.id, "headset");
    strcpy((*out)->info.name, "headset");
    return 1;
}

static void event(const char *json, void *user)
{
    (void)user;
    if (strstr(json, "sink_stall")) ++warnings;
}

static int cancel(void *user) { return *(int *)user; }

#ifdef MA_HAS_PULSEAUDIO
static int writes;
static int cancelled;
static ma_pa_operation_state_t pending(const ma_pa_operation *op)
{
    (void)op;
    return MA_PA_OPERATION_RUNNING;
}
static int disconnected(ma_pa_mainloop *loop, int block, int *ret)
{
    (void)loop; (void)ret;
    return block ? 0 : -1;
}
static void cancel_op(ma_pa_operation *op)
{
    (void)op;
    ++cancelled;
}
static size_t no_space(const ma_pa_stream *stream)
{
    (void)stream;
    ++writes;
    return 0;
}
#endif

int main(void)
{
    int stopping = 1;
    float pcm[16] = {0};
    player_start_options opts = PLAYER_START_OPTIONS_DEFAULT;
    opts.start_paused = 1;
    PlayerCtx *p = player_stream_open("headset", &opts, 48000, 2, event, &stopping);
    CHECK(p && player_stream_write(p, pcm, 8) == 0);
    CHECK(player_stream_check_output(p) == 0);
    player_stream_set_pos_base(p, 1234);
    connected = 0;
    CHECK(player_stream_switch_sink(p, "headset") < 0);
    CHECK(player_stream_missing(p));
    player_command(p, "play", NULL, NULL);
    CHECK(player_stream_check_output(p) == 1);
    player_stream_retry_later(p);
    CHECK(player_stream_check_output(p) < 0 && warnings == 1);
    player_command(p, "pause", NULL, NULL);
    CHECK(player_stream_check_output(p) == 0);
    connected = 1;
    CHECK(player_stream_switch_sink(p, "headset") == 0);
    CHECK(player_stream_played_ms(p) == 1234 && QA_LOAD_ACQ(&p->ring_w) == 8);
    CHECK(!ma_device_is_started(&p->stream_device));
    player_command(p, "play", NULL, NULL);
    CHECK(ma_device_is_started(&p->stream_device));
    /* 后端自行停机，缓存的 started 仍为真。 */
    CHECK(ma_device_stop(&p->stream_device) == MA_SUCCESS);
    memset(p->ring, 0, p->ring_cap * p->stream_dev_ch * sizeof(float));
    QA_STORE_REL(&p->ring_w, QA_LOAD_ACQ(&p->ring_r) + p->ring_cap);
    CHECK(player_stream_check_output(p) == 1);
    player_stream_set_cancel(p, cancel);
    CHECK(player_stream_write(p, pcm, 8) < 0 && !p->write_lost);
    player_command(p, "play", NULL, NULL);
    CHECK(ma_device_is_started(&p->stream_device));
    player_stop(p);

#ifdef MA_HAS_PULSEAUDIO
    /* 服务端报告可写，但蓝牙挂起时实际可写 0，必须交还主循环。 */
    ma_device dev = {0};
    ma_context ctx = {0};
    ctx.pulse.pa_stream_writable_size = (ma_proc)no_space;
    dev.pContext = &ctx;
    dev.playback.internalFormat = ma_format_f32;
    dev.playback.internalChannels = 2;
    ma_device__set_state(&dev, ma_device_state_started);
    ma_device_on_write__pulse((ma_pa_stream *)&dev, 128, &dev);
    CHECK(writes == 1);
    ctx.pulse.pa_operation_get_state = (ma_proc)pending;
    ctx.pulse.pa_mainloop_iterate = (ma_proc)disconnected;
    ctx.pulse.pa_operation_cancel = (ma_proc)cancel_op;
    CHECK(ma_wait_for_operation__pulse(&ctx, NULL, (ma_pa_operation *)&dev) != MA_SUCCESS);
    CHECK(cancelled == 1);
#endif
    return 0;
}
