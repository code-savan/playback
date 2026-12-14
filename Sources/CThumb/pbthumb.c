#include "pbthumb.h"

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

struct pb_thumb {
    AVFormatContext *fmt;
    AVCodecContext *dec;
    AVStream *st;
    int stream_index;
    struct SwsContext *sws;
    int sws_src_w, sws_src_h, sws_src_fmt, sws_dst_w, sws_dst_h;
    AVPacket *pkt;
    AVFrame *frame;
};

static int find_video_stream(AVFormatContext *fmt) {
    int best = -1;
    int64_t best_px = -1;
    for (unsigned i = 0; i < fmt->nb_streams; i++) {
        AVStream *s = fmt->streams[i];
        if (s->codecpar->codec_type != AVMEDIA_TYPE_VIDEO) continue;
        if (s->disposition & AV_DISPOSITION_ATTACHED_PIC) continue; // cover art
        int64_t px = (int64_t)s->codecpar->width * s->codecpar->height;
        if (px > best_px) { best_px = px; best = (int)i; }
    }
    return best;
}

pb_thumb *pb_thumb_open(const char *path) {
    pb_thumb *t = calloc(1, sizeof(*t));
    if (!t) return NULL;
    t->stream_index = -1;
    if (avformat_open_input(&t->fmt, path, NULL, NULL) < 0) goto fail;
    t->fmt->probesize = 5 * 1024 * 1024;
    if (avformat_find_stream_info(t->fmt, NULL) < 0) goto fail;
    t->stream_index = find_video_stream(t->fmt);
    if (t->stream_index < 0) goto fail;
    t->st = t->fmt->streams[t->stream_index];
    for (unsigned i = 0; i < t->fmt->nb_streams; i++)
        if ((int)i != t->stream_index) t->fmt->streams[i]->discard = AVDISCARD_ALL;

    const AVCodec *codec = avcodec_find_decoder(t->st->codecpar->codec_id);
    if (!codec) goto fail;
    t->dec = avcodec_alloc_context3(codec);
    if (!t->dec) goto fail;
    if (avcodec_parameters_to_context(t->dec, t->st->codecpar) < 0) goto fail;
    t->dec->thread_count = 0;
    t->dec->flags2 |= AV_CODEC_FLAG2_FAST;
    if (avcodec_open2(t->dec, codec, NULL) < 0) goto fail;
    t->pkt = av_packet_alloc();
    t->frame = av_frame_alloc();
    if (!t->pkt || !t->frame) goto fail;
    return t;
fail:
    pb_thumb_close(t);
    return NULL;
}

void pb_thumb_close(pb_thumb *t) {
    if (!t) return;
    if (t->sws) sws_freeContext(t->sws);
    if (t->frame) av_frame_free(&t->frame);
    if (t->pkt) av_packet_free(&t->pkt);
    if (t->dec) avcodec_free_context(&t->dec);
    if (t->fmt) avformat_close_input(&t->fmt);
    free(t);
}

static int stream_rotation(AVStream *st) {
    const AVPacketSideData *sd = av_packet_side_data_get(st->codecpar->coded_side_data,
                                                         st->codecpar->nb_coded_side_data,
                                                         AV_PKT_DATA_DISPLAYMATRIX);
    if (!sd || sd->size < 9 * 4) return 0;
    double r = -av_display_rotation_get((const int32_t *)sd->data);
    if (isnan(r)) return 0;
    int deg = ((int)lround(r) % 360 + 360) % 360;
    deg = (deg + 45) / 90 * 90 % 360;
    return deg;
}

static void display_size(pb_thumb *t, int *w, int *h) {
    AVCodecParameters *p = t->st->codecpar;
    AVRational sar = av_guess_sample_aspect_ratio(t->fmt, t->st, NULL);
    *w = p->width;
    *h = p->height;
    if (sar.num > 0 && sar.den > 0 && sar.num != sar.den)
        *w = (int)lround((double)p->width * sar.num / sar.den);
}

int pb_thumb_get_info(pb_thumb *t, pb_thumb_info *out) {
    if (!t || !out) return -1;
    memset(out, 0, sizeof(*out));
    if (t->fmt->duration > 0) out->duration = (double)t->fmt->duration / AV_TIME_BASE;
    else if (t->st->duration > 0) out->duration = t->st->duration * av_q2d(t->st->time_base);
    display_size(t, &out->width, &out->height);
    out->rotation = stream_rotation(t->st);
    int trc = t->st->codecpar->color_trc;
    out->is_hdr = (trc == AVCOL_TRC_SMPTE2084 || trc == AVCOL_TRC_ARIB_STD_B67);
    out->codec = avcodec_get_name(t->st->codecpar->codec_id);
    return 0;
}

static int decode_next(pb_thumb *t) {
    for (;;) {
        int r = avcodec_receive_frame(t->dec, t->frame);
        if (r == 0) return 0;
        if (r != AVERROR(EAGAIN)) return r;
        r = av_read_frame(t->fmt, t->pkt);
        if (r < 0) {
            avcodec_send_packet(t->dec, NULL); // drain
            r = avcodec_receive_frame(t->dec, t->frame);
            return r;
        }
        if (t->pkt->stream_index == t->stream_index) avcodec_send_packet(t->dec, t->pkt);
        av_packet_unref(t->pkt);
    }
}

int pb_thumb_frame_at(pb_thumb *t, double seconds, int max_width, int max_height, int exact, pb_thumb_frame *out) {
    if (!t || !out) return -1;
    memset(out, 0, sizeof(*out));
    AVRational tb = t->st->time_base;
    int64_t start = t->st->start_time != AV_NOPTS_VALUE ? t->st->start_time : 0;
    int64_t target = start + (int64_t)(seconds / av_q2d(tb));
    if (av_seek_frame(t->fmt, t->stream_index, target, AVSEEK_FLAG_BACKWARD) < 0)
        av_seek_frame(t->fmt, -1, (int64_t)(seconds * AV_TIME_BASE), AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY);
    avcodec_flush_buffers(t->dec);

    int guard = 0;
    for (;;) {
        if (decode_next(t) < 0) return -2;
        int64_t pts = t->frame->best_effort_timestamp;
        if (!exact || pts == AV_NOPTS_VALUE || pts >= target || ++guard > 600) break;
        av_frame_unref(t->frame);
    }

    int sw, sh;
    display_size(t, &sw, &sh);
    if (sw <= 0 || sh <= 0) { sw = t->frame->width; sh = t->frame->height; }
    double scale = fmin((double)max_width / sw, (double)max_height / sh);
    if (scale > 1) scale = 1;
    int dw = (int)fmax(2, lround(sw * scale)) & ~1;
    int dh = (int)fmax(2, lround(sh * scale)) & ~1;

    if (!t->sws || t->sws_src_w != t->frame->width || t->sws_src_h != t->frame->height ||
        t->sws_src_fmt != t->frame->format || t->sws_dst_w != dw || t->sws_dst_h != dh) {
        if (t->sws) sws_freeContext(t->sws);
        t->sws = sws_getContext(t->frame->width, t->frame->height, t->frame->format,
                                dw, dh, AV_PIX_FMT_BGRA, SWS_BILINEAR, NULL, NULL, NULL);
        t->sws_src_w = t->frame->width; t->sws_src_h = t->frame->height;
        t->sws_src_fmt = t->frame->format; t->sws_dst_w = dw; t->sws_dst_h = dh;
        if (!t->sws) { av_frame_unref(t->frame); return -3; }
    }
    int stride = dw * 4;
    uint8_t *buf = malloc((size_t)stride * dh);
    if (!buf) { av_frame_unref(t->frame); return -4; }
    uint8_t *dst[4] = { buf, NULL, NULL, NULL };
    int dst_stride[4] = { stride, 0, 0, 0 };
    sws_scale(t->sws, (const uint8_t *const *)t->frame->data, t->frame->linesize, 0, t->frame->height, dst, dst_stride);
    // Force opaque alpha.
    for (int y = 0; y < dh; y++) {
        uint8_t *row = buf + (size_t)y * stride;
        for (int x = 0; x < dw; x++) row[x * 4 + 3] = 255;
    }
    int64_t pts = t->frame->best_effort_timestamp;
    out->pts = pts == AV_NOPTS_VALUE ? seconds : (pts - start) * av_q2d(tb);
    out->data = buf;
    out->width = dw;
    out->height = dh;
    out->stride = stride;
    av_frame_unref(t->frame);
    return 0;
}

void pb_thumb_free_frame(pb_thumb_frame *f) {
    if (f && f->data) { free(f->data); f->data = NULL; }
}
