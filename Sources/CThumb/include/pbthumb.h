#ifndef PBTHUMB_H
#define PBTHUMB_H

#include <stdint.h>
#include "pbaudio.h"

/// Small FFmpeg-based frame grabber used for timeline thumbnails, folder
/// posters and the Quick Look extensions. One handle per file; not thread-safe.
typedef struct pb_thumb pb_thumb;

typedef struct {
    double duration;      // seconds, 0 if unknown
    int width;            // display width (sample aspect applied, rotation not applied)
    int height;
    int rotation;         // clockwise degrees: 0, 90, 180, 270
    int is_hdr;           // 1 if PQ or HLG transfer
    const char *codec;    // short codec name, owned by FFmpeg
} pb_thumb_info;

typedef struct {
    uint8_t *data;        // BGRA, premultiplied (opaque), free with pb_thumb_free_frame
    int width;
    int height;
    int stride;
    double pts;           // seconds of the frame actually returned
} pb_thumb_frame;

pb_thumb *pb_thumb_open(const char *path);
void pb_thumb_close(pb_thumb *t);
int pb_thumb_get_info(pb_thumb *t, pb_thumb_info *out);

/// Decodes the frame at `seconds` scaled to fit within max_width x max_height.
/// exact = 0 returns the nearest keyframe at or before (fast); exact = 1 decodes forward to the time.
/// Returns 0 on success.
int pb_thumb_frame_at(pb_thumb *t, double seconds, int max_width, int max_height, int exact, pb_thumb_frame *out);
void pb_thumb_free_frame(pb_thumb_frame *f);

#endif
