#ifndef PBAUDIO_H
#define PBAUDIO_H

/// Decodes one audio track of any file FFmpeg can open into a mono 16-bit WAV, for on-device
/// speech recognition. Returns 0 on success, -2 if the file has no audio, -3 if cancelled.
typedef void (*pb_audio_progress)(double fraction, void *ctx);

int pb_extract_audio(const char *in_path, const char *out_path, int stream_hint, int rate,
                     volatile int *cancel, pb_audio_progress progress, void *ctx);

#endif
