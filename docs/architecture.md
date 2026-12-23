# Architecture

## Why client + server

Multistreaming from the Mac means uploading the full stream once per platform: 3 destinations at 6 Mbps is 18 Mbps of sustained upload, and one hiccup on home internet hits every platform. Instead:

```
 Mac (Parallax client)                          Cloud (parallax-server)
 ┌──────────────────────────────┐   1 uplink    ┌───────────────────────────┐   RTMP(S)  ┌─ YouTube
 │ capture → compose → encode   │ ────────────▶ │ ingest → relay (no re-enc) │ ─────────▶ ├─ X
 │ local recording (full qual.) │  SRT / RTMP   │                           │            └─ Twitch …
 │ UI: scenes, mixer, chat      │ ◀──────────── │ chat hub + platform OAuth │ ◀── platform chat APIs
 └──────────────────────────────┘  REST + WS    └───────────────────────────┘
```

- **Bandwidth**: the Mac uploads once, and the data center handles the fan-out.
- **Resilience**: per-destination reconnects happen server-side, next to the platforms.
- **Secrets**: platform OAuth tokens and stream keys live on the server. The client holds one bearer token (in an owner-only `secrets.json` next to the profile; not the Keychain, which re-prompts after every rebuild of a build without a team ID).
- **Recording stays local** and uses its own encoder at higher bitrate, so uplink trouble never affects the recording.
- **Either side can restart mid-broadcast.** While the app isn't sending, the server plays a "We'll be right back" slate, so platforms never see the stream stop. A broadcast outlives the app that started it, and the next launch picks it back up. See [Restarting mid-broadcast](../server/README.md#restarting-mid-broadcast).

Costs: roughly 0.5–1 s of extra latency from the extra hop, plus a small VM. Prefer a host with generous included egress (DigitalOcean, Hetzner) over AWS, where egress is billed per GB.

**Server: Rust, with media handled by existing tools.** MediaMTX receives the stream and ffmpeg relays it without re-encoding; the Rust server (axum, tokio) runs them, holds platform sign-ins, and bridges chat. Platforms are added one at a time, starting with Twitch, whose public API covers streaming and chat without partner approval. See [`server/README.md`](../server/README.md).

## Client

```
Camera  ─┐                                                   ┌─▶ PreviewSink   (AVSampleBufferDisplayLayer)
Display ─┼─▶ VideoSourceNode ─▶ VideoFrameBuffer (delay) ─┐  │
Window  ─┤                                                ├─▶ Compositor ─────┼─▶ Recorder      (AVAssetWriter, H.264/HEVC + AAC)
Image / Color / Chat overlays ────────────────────────────┘  (Core Image,   │
                                                              Metal, 30/60)  └─▶ Uplink        (HaishinKit: H.264 + AAC → SRT)
Mic / interface ─┐
System audio ────┴─▶ PCMNormalizer ─▶ DelayBuffer ─▶ ChannelStrip ─▶ AudioMixer ─▶ same sinks
                     (48 kHz float)   (sync delay,   (HPF, gate, EQ, (10 ms chunks,
                                      jitter, drift) gain, mute)     host clock, limiter)
Music library ──▶ SongPlayer ──────── (pulled) ──▶ Ducker ─▶ ChannelStrip ─┘
                  (decodes ahead,                  (under mics)
                   gapless, fades)
```

Modules (`client/Sources`):

| Module | Responsibility |
|---|---|
| `ParallaxCore` | `Profile` model (sources, scenes, settings), persistence, layout math, DSP. No AVFoundation, so it's fast to unit test. |
| `ParallaxMedia` | Capture nodes, compositor, mixer, recorder, `Uplink` (stream to the server), `MediaEngine`. Everything that consumes the program output is a `MediaSink`. |
| `ParallaxRemote` | Wire types mirroring `server/internal/protocol`, `BroadcastService` protocol, HTTP/websocket client, and a mock. |
| `ParallaxApp` | SwiftUI UI. `AppModel` edits the `Profile`, and `MediaEngine.apply(_:)` reconciles running captures against it. |

Key decisions:

- **Sources are global, scenes reference them.** A camera used in five scenes is captured once, and its delay applies everywhere.
- **Everything runs on the host clock** (`CACurrentMediaTime`). The compositor ticks at the output fps. The mixer pulls 10 ms chunks and absorbs device clock drift in each input's `DelayBuffer`.
- **Delays**: video delay keeps a short history of frames (copied out of the capture pool). Audio delay is a ring-buffer offset, and changing it live inserts silence or drops audio.
- **Music is pulled, not pushed.** Captures push audio into a `DelayBuffer`, but `SongPlayer` is an `AudioPullSource` the mixer reads on its own clock, so files never drift or overrun. The mixer processes microphones first each chunk, and inputs with ducking on turn down while any unmuted mic is above -40 dBFS. The library (`library.json` plus copies of the song files) lives in a `Music` folder next to the profile.
- **Suno Player mode** captures the Suno window with a Core Audio process tap (`WebAudioNode`). WebKit plays page audio from helper processes, and the tap includes only the ones macOS holds Parallax responsible for, never Parallax itself (its monitor would feed back) or other apps. `Profile.musicMode` picks which music input runs: the library player or the tap.
- **Recording can write several files at once**: the program and/or scenes on their own (say, a full-frame camera scene and a screen scene to edit together later). Each recorded scene is a feed the compositor renders in the program's tick, with the same timestamp and without sources left out of the recording. Recorders join and leave the sinks together and hold audio that arrives before their first frame, so every file starts and ends on the same frame and audio sample. QuickTime files also carry matching time-of-day timecode. While recording or streaming, the engine keeps the Mac and its displays awake and opts out of App Nap.
- **Effects are a pure function of time.** `StageEffects` holds only when each effect started; `EffectFrame` works out the picture from that. The compositor applies it after the scene's own sources and before any chat overlays on top. The bomb, punch, orchestra, and kids are mixed from public domain recordings by `scripts/make-effect-sounds.py`, and ship in the app as `Support/Sounds/*.m4a` (sources are listed there); the glitch and camera shutter are synthesized in `EffectSounds`. (Don't use macOS's speaking voices or iMovie's sound effects for one: their licenses keep them out of anything shared publicly.) They're added to every mix after the inputs, where no gate or ducking touches them. The glitch moves the picture but keeps its brightness, so it never flashes.
- **Chat overlays are just sources.** The engine renders chat into images the compositor places like any other source. The feed and featured message are drawn once per change, then slid and faded by Core Image each frame. The emoji storm (`EmojiStormNode`) draws each frame ahead on its own queue, and nothing between storms.
- **Stream health and adaptive bitrate.** While sending, `Uplink` reads SRT's statistics once a second (`UplinkStats`: bitrate sent, round trip, loss, how much is waiting to be delivered, drops) and the control bar shows them next to each relay's state. A stream backs up in two places: on this Mac when its connection to the server is too slow, and at a relay when a platform takes video slower than it arrives (with the built-in server, the relays are what use your upload). The server reports the second as each destination's `lagMs`. `BitrateController` (in `ParallaxCore`, so it's unit tested) turns the encoder down when either grows and back up in steps once the stream has kept up for a while, taking back any raise that makes it fall behind again. For a slow relay it goes straight to the bitrate that relay is sending, then waits for it to catch up. Changing the bitrate doesn't restart the encoder.

## Roadmap

1. **Uplink**: done. `Uplink` hands the program to HaishinKit, which encodes with VideoToolbox (H.264) and AAC and sends MPEG-TS over SRT.
2. **Server**: SRT ingest, ffmpeg `-c copy` relay, Twitch, and YouTube (sign-in, stream keys, chat both ways) are in. Next: deploy to a VM, then more platforms one at a time.
3. **Replace Loopback / virtual camera**: headphone monitoring output, a CoreMediaIO camera extension (needs Xcode and a signing identity), and possibly a virtual audio device.
4. **Studio polish**: preview/program ("studio mode"), hotkeys, compressor and voice-isolation filters, per-scene audio.

X's chat API is approval-only, so the client reads X chat from X's own chat page in a web view (`XChatReader`) instead of through the server. Sending types into that page's chat box and clicks Send.
