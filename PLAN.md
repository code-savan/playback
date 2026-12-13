# Playback v1 plan

Free, open-source Mac video player that feels like Apple made it. No subscription, no paid tier, works fully offline.
Written 2026-12-13. **Approved by Eric 2026-12-13.**

## Decisions

- **Oldest macOS: 12 Monterey.** Runs on Macs from about 2015 onward (MacBook Air/Pro 2015, iMac late 2015, Mac mini 2014) and on every newer version up to macOS 26. Going older (macOS 11) would mean building most of the interface without modern SwiftUI for the small share of 2013–2014 Macs, which would slow v1 and hurt polish. Newer-only features (Generate Subtitles on 26, Liquid Glass on 26) switch on automatically where available.
- **Licence: GPL-3.0** (same as IINA; the standard choice for an open-source player built on mpv/FFmpeg).
- **Repo:** public, `github.com/code-savan/playback`.
- **Name and domain:** "Playback" is a working name. The domain waits until the app is built; the name can still change.

## 1. Name check (2026-12-13)

| Item | Status |
|---|---|
| GitHub `github.com/playback` | **Taken.** A dormant personal account from 2011 (2 small repos). `PlaybackApp` is also taken. Repo lives at `code-savan/playback`. |
| playback.app | **Taken** (registered at Spaceship, live site). |
| getplayback.com | **Taken** (since 2019, live site). |
| tryplayback.com | **Taken** (since 2022, redirects elsewhere). |
| playbackapp.com | **Taken** (since 2021, NameBright). |
| useplayback.com | Taken, listed for sale on Afternic. |
| playbackmac.com | **Looks free** (whois: no match). |
| getplayback.app, playbackplayer.app | No DNS records, probably free; confirm at a registrar. |
| Other Mac apps | No App Store video player named exactly "Playback". Nearby: **PlaybackPro** (video looper, plus an older pro show-control app of the same name). "Playback" is also a generic word in many app and music products. Moderate confusion risk, low trademark risk. Pair it with a word in search and store listings: "Playback – Video Player". |

Nothing was bought or registered.

## 2. What v1 ships (small and polished)

1. **Plays nearly every file**: MKV, MP4/MOV, WebM, AVI; H.264, HEVC, AV1, VP9, ProRes; AAC, AC3/EAC3, DTS, FLAC, Opus.
2. **Correct HDR**: HDR10 and HLG shown in true brightness on HDR screens and tone-mapped on SDR screens. Dolby Vision for MP4/MOV files (see section 3).
3. **Great subtitles**: SRT, ASS/SSA (with styling), WebVTT, embedded and image subtitles (PGS, VobSub). Drag-and-drop, sync nudge (`[` and `]` keys), size and position controls.
4. **Generate Subtitles**: one button, Apple's built-in on-device speech, no model bundled (section 5).
5. **Resume** where you left off, per file.
6. **Picture in Picture**.
7. **Borderless window** with controls that fade away, plus full screen.
8. **Fast launch**: a window on screen in under 0.5 s on Apple silicon.
9. **Large hover thumbnails** on the timeline.
10. **Folder grid**: open a folder and every tile plays a live, muted preview on hover.
11. **Finder Quick Look** for MKV and other formats Finder can't preview, plus Finder thumbnails for them.
12. **Copy current frame** (⌘⇧C) to the clipboard.
13. Native Mac basics: menus, shortcuts, Now Playing and media keys, Dark Mode, accessibility (VoiceOver labels, Reduce Motion).

### Waits for later

- **v1.1**: floating "glance" mode (small always-on-top window), playlists and queue, audio track and delay controls polished, subtitle **download** (OpenSubtitles needs an API key and an account flow).
- **v1.2**: frame-accurate trim, clip export and GIF export.
- **v1.3**: notch mode that ties into Veylit, Dolby Vision inside MKV.
- **Later, maybe**: "Open in Playback" browser extension, AirPlay/casting, network shares (SMB) browsing.
- **Not planned**: AI features that need big model downloads, YouTube playback.

## 3. Tech stack

**App shell:** Swift, SwiftUI for windows, grid, settings and overlays; AppKit where SwiftUI falls short (borderless window, the video layer, menus, precise mouse tracking). Universal app (Apple silicon and Intel), because many users in Nigeria are on older Intel Macs.

**Playback engine: hybrid, behind one `PlayerEngine` interface.**

| | mpv (libmpv, like IINA) | AVFoundation (Apple's) | Hybrid |
|---|---|---|---|
| MKV, WebM, AVI | Yes | No | Yes (mpv) |
| HEVC, H.264 | Yes (hardware) | Yes (hardware) | Yes |
| AV1 | Yes (software, or hardware on M3+) | Only on M3+ hardware | Yes |
| VP9 | Yes | Limited, not in MKV | Yes (mpv) |
| HDR10 / HLG | Good, needs careful setup | Excellent, real EDR | Excellent |
| Dolby Vision | Partial (tone mapped) | Native, correct | Native for MP4/MOV |
| PiP, Now Playing, power use | Hand-built | Built in | Built in for native files |
| Licence | LGPL if built without GPL parts; GPL otherwise | Free with macOS | Fine for open source |
| App size | +30–45 MB per CPU type | 0 MB | +30–45 MB |

**Choice:** AVFoundation plays every file it can (MP4, MOV, M4V with H.264, HEVC, ProRes, Dolby Vision, and AV1 where the Mac supports it). That gives the best HDR, Dolby Vision, PiP and battery life. Everything else goes to libmpv (MKV, WebM, VP9, DTS, ASS subtitles). The app picks the engine when a file opens; the user never sees the switch. Subtitles are drawn by our own renderer on top of both engines (libass for ASS styling), so they look the same either way.

Why not mpv only: Dolby Vision and HDR look clearly better through Apple's pipeline, and PiP with mpv needs private Apple frameworks (what IINA does). Why not AVFoundation only: no MKV, which is the most common format people download.

**Licence:** GPL-3.0 for the app (same as IINA, keeps it simple with FFmpeg and libass). Build mpv and FFmpeg with hardware decoding on and no non-free parts.

**Size target:** under 60 MB download, built from source with unused FFmpeg codecs stripped.

## 4. How the preview features work

**Timeline hover thumbnails.** When a file opens, a background job decodes one keyframe every few seconds at small size (AVAssetImageGenerator for native files; FFmpeg directly for the rest), so it never slows playback. Frames are saved to a small cache on disk keyed by file and size, so the second open is instant. Hovering shows the nearest cached frame at once, then a sharp exact frame a moment later.

**Folder preview grid.** Each tile shows a poster frame from the same cache. On hover, the tile plays a short muted preview: a strip of 8–12 small clips sampled across the video, decoded at tile size only. Only the hovered tile plays, so hundreds of tiles stay smooth. Posters are made lazily as tiles scroll into view, newest first, and pause when on battery under 20%.

**Quick Look extension.** Two system extensions inside the app: a **Thumbnail** extension (Finder icons for MKV/WebM) and a **Preview** extension (press Space on an MKV to play it). Both are sandboxed and share one small framework with the FFmpeg decoder, so they don't load the whole app. The preview plays at the file's size with basic controls. Formats Finder already handles are left to Finder.

## 5. Generate Subtitles (Apple's speech, no models bundled)

- Uses **SpeechAnalyzer + SpeechTranscriber** (new in macOS 26). Runs on the Mac, much faster than Whisper, and nothing is uploaded.
- Flow: extract the audio track to a temporary file → transcribe → turn the timed segments into an SRT → load it as a subtitle track, with a progress bar and a cancel button. Save the SRT next to the video.
- Uses the file-based API (`start(inputAudioFile:)`), which developers report as the reliable path on 26.x.
- **No model in our app.** macOS downloads its own speech files once per language (managed by the system, shared with other apps). After that it works offline. Playback shows a clear one-time "Download English speech (about X MB)" step through Apple's asset API.
- Languages are Apple's list (English and major world languages). Nigerian languages like Yoruba, Hausa and Igbo are likely not supported at first; say so in the UI.

**Minimum macOS.** Generate Subtitles needs macOS 26. Everything else works on older systems. **The app needs macOS 12 Monterey or later** (see Decisions), and the Generate Subtitles button appears only on macOS 26. The design uses Liquid Glass on macOS 26 and the standard materials before that. Engine, Quick Look extensions, HDR (EDR) and PiP all work on 12.

## 6. Milestones

1. **Foundation**: project setup, build mpv/FFmpeg universal and reproducible, engine interface, open a file and play it through both engines. Window and launch speed measured from day one.
2. **Player feel**: borderless window, fading controls, timeline, keyboard and trackpad, full screen, resume, Now Playing, copy frame.
3. **HDR and Dolby Vision**: EDR setup, tone mapping on SDR screens, tested on a sample set (HDR10, HLG, DV profile 5/8, 10-bit AV1).
4. **Subtitles**: own renderer, libass, sync, styling, embedded tracks.
5. **Previews**: thumbnail cache, timeline hover, folder grid with hover clips.
6. **Quick Look**: thumbnail and preview extensions.
7. **Generate Subtitles** (macOS 26).
8. **PiP**, accessibility pass, design polish pass.
9. **Release**: Developer ID signing and notarization, Sparkle updates, DMG, Homebrew cask, website, GitHub README with GIFs.

Each milestone ends with a working build Eric can try.

