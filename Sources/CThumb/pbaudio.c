#include "pbaudio.h"

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libswresample/swresample.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <stdio.h>
#include <string.h>

static void put32(FILE *f, uint32_t v) { uint8_t b[4] = { v, v >> 8, v >> 16, v >> 24 }; fwrite(b, 1, 4, f); }
static void put16(FILE *f, uint16_t v) { uint8_t b[2] = { v, v >> 8 }; fwrite(b, 1, 2, f); }

static void write_header(FILE *f, int rate, uint32_t data_bytes) {
    fseek(f, 0, SEEK_SET);
    fwrite("RIFF", 1, 4, f); put32(f, 36 + data_bytes); fwrite("WAVE", 1, 4, f);
    fwrite("fmt ", 1, 4, f); put32(f, 16); put16(f, 1); put16(f, 1);
    put32(f, rate); put32(f, rate * 2); put16(f, 2); put16(f, 16);
    fwrite("data", 1, 4, f); put32(f, data_bytes);
}

int pb_extract_audio(const char *in_path, const char *out_path, int stream_hint, int rate,
                     volatile int *cancel, pb_audio_progress progress, void *ctx) {
    AVFormatContext *fmt = NULL;
    AVCodecContext *dec = NULL;
    SwrContext *swr = NULL;
    AVPacket *pkt = NULL;
    AVFrame *frame = NULL;
    FILE *out = NULL;
    int ret = -1;
    uint32_t bytes = 0;
    int16_t *buf = NULL;
    int buf_cap = 0;

    if (avformat_open_input(&fmt, in_path, NULL, NULL) < 0) goto done;
    if (avformat_find_stream_info(fmt, NULL) < 0) goto done;

    int idx = -1;
    if (stream_hint >= 0 && stream_hint < (int)fmt->nb_streams &&
        fmt->streams[stream_hint]->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) idx = stream_hint;
    if (idx < 0) idx = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (idx < 0) { ret = -2; goto done; }
    for (unsigned i = 0; i < fmt->nb_streams; i++) if ((int)i != idx) fmt->streams[i]->discard = AVDISCARD_ALL;

    AVStream *st = fmt->streams[idx];
    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) goto done;
    dec = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(dec, st->codecpar);
    if (avcodec_open2(dec, codec, NULL) < 0) goto done;

    AVChannelLayout mono = AV_CHANNEL_LAYOUT_MONO;
    if (swr_alloc_set_opts2(&swr, &mono, AV_SAMPLE_FMT_S16, rate,
                            &dec->ch_layout, dec->sample_fmt, dec->sample_rate, 0, NULL) < 0) goto done;
    if (swr_init(swr) < 0) goto done;

    out = fopen(out_path, "wb");
    if (!out) goto done;
    write_header(out, rate, 0);

    double duration = fmt->duration > 0 ? fmt->duration / (double)AV_TIME_BASE : 0;
    double tb = av_q2d(st->time_base);
    double last_report = -10;
    pkt = av_packet_alloc();
    frame = av_frame_alloc();

    int flushing = 0;
    while (1) {
        if (cancel && *cancel) { ret = -3; goto done; }
        if (!flushing) {
            int r = av_read_frame(fmt, pkt);
            if (r < 0) { flushing = 1; avcodec_send_packet(dec, NULL); }
            else {
                if (pkt->stream_index == idx) avcodec_send_packet(dec, pkt);
                av_packet_unref(pkt);
            }
        }
        int got_any = 0;
        while (avcodec_receive_frame(dec, frame) == 0) {
            got_any = 1;
            int want = swr_get_out_samples(swr, frame->nb_samples);
            if (want > buf_cap) { buf_cap = want; buf = av_realloc(buf, buf_cap * sizeof(int16_t)); }
            uint8_t *o = (uint8_t *)buf;
            int n = swr_convert(swr, &o, want, (const uint8_t **)frame->extended_data, frame->nb_samples);
            if (n > 0) { fwrite(buf, sizeof(int16_t), n, out); bytes += n * 2; }
            if (progress && duration > 0 && frame->pts != AV_NOPTS_VALUE) {
                double t = frame->pts * tb;
                if (t - last_report > 5) { last_report = t; progress(t / duration, ctx); }
            }
            av_frame_unref(frame);
        }
        if (flushing && !got_any) break;
    }
    // drain the resampler
    if (buf_cap < 4096) { buf_cap = 4096; buf = av_realloc(buf, buf_cap * sizeof(int16_t)); }
    for (;;) {
        uint8_t *o = (uint8_t *)buf;
        int n = swr_convert(swr, &o, buf_cap, NULL, 0);
        if (n <= 0) break;
        fwrite(buf, sizeof(int16_t), n, out); bytes += n * 2;
    }
    write_header(out, rate, bytes);
    ret = 0;

done:
    if (out) fclose(out);
    if (ret != 0 && out_path) remove(out_path);
    av_free(buf);
    av_frame_free(&frame);
    av_packet_free(&pkt);
    swr_free(&swr);
    avcodec_free_context(&dec);
    avformat_close_input(&fmt);
    return ret;
}
