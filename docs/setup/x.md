# X setup

One-time setup, about 5 minutes. You need a running [`parallax-server`](../../server/README.md) and an X account that can go live (X Premium).

X's API is approval-only, so Parallax sends video to a Media Studio source, then starts the broadcast by clicking through X's Live Studio for you in a Parallax window. You end each broadcast there. Parallax reads X chat from X's own chat page (see [Chat](#chat)).

## 1. Create a source

1. Go to [studio.x.com](https://studio.x.com) › **Producer** › **Sources** and click **Create Source**. (Live Studio, Producer's replacement, works the same way.)
2. Keep **RTMP**, pick the region nearest the server, and click **Create**.
3. Copy the **server URL** and the **stream key**.

## 2. Configure the server

In Parallax, open **Settings › Server**, fill in **X server URL**, **X stream key**, and **X username** (your handle, for chat), and click **Save & Restart Server**.

Running the server yourself (**Another machine**)? Add to `server/.env` (or your host's environment) and restart it instead:

```
X_RTMP_URL=rtmps://va.pscp.tv:443/x
X_STREAM_KEY=your-stream-key
X_USERNAME=your-handle
```

Use your source's URL; the region prefix varies. A plain `rtmp://` URL is switched to RTMPS. `X_USERNAME` is optional; Parallax needs it to find your chat at `x.com/your-handle/livechat`.

## 3. Go live

1. In Parallax, click **Go Live**, check **X**, fill in **Title** (and **Thumbnail** if you like), and click **Start Broadcast**.
2. Parallax opens X's [Live Studio](https://studio.x.com/live) in an **X Live Studio** window and does the clicking: **New Livestream**, your title, your thumbnail on the **Thumbnail** tab, then **Go Live** once X is getting your video (up to a minute). The line under the window title says how it went.

The first time, sign in to X in that window (it shares the sign-in with the X Chat window), then start the broadcast there by hand. If Live Studio comes up blank, Parallax reloads it and tries once more. If a step still fails, Parallax shows a warning on the X row of the Go Live window and posts a notification (click it to open Live Studio and finish by hand). If notifications are off for Parallax in System Settings › Notifications, its Dock icon bounces instead. This depends on how Live Studio's page is built, so it can break when X changes it. Each step is logged (Console app, subsystem `com.bddicken.parallax`, category `x-live-studio`), including what was on the page when a step failed.

Closed the window? Click **Go Live on X…** on the X row in Parallax's Go Live window.

To finish, click **End Broadcast** in Parallax. It ends the X broadcast in Live Studio too: on the broadcast's own page it clicks **End livestream**, confirms, and waits for X to take the button away. You can use the Live Studio window for anything else while you're live. When ending, Parallax goes back to the broadcast's page by itself, and if it can't, finds the broadcast under **Live Now** in Live Studio's list. If that fails, the warning's notification opens Live Studio so you can end it by hand.

To check this without ending anything, launch a debug build with `PARALLAX_DEBUG_END_DRY_RUN=x`: it goes to where **End Broadcast** would and finds the button without clicking it. `PARALLAX_DEBUG_X_INSPECT=<Live Studio URL>` logs what's on a page. What's known about Live Studio's pages is in [x-live-studio-notes.md](../x-live-studio-notes.md).

The default stream settings (1080p, 6 Mbps, 2 s keyframes) meet X's limits.

## Troubleshooting

| Problem | Fix |
|---|---|
| X isn't in the Go Live list | Set both variables and restart the server. |
| No preview in Media Studio | The broadcast must use the source whose key is in `X_STREAM_KEY`. |
| **Error** on the X row | Hover over it for the reason, usually a wrong URL or key. |
| X is still live after **End Broadcast** | Open **X Live Studio**, find the broadcast under **Live Now**, and click **End livestream** on its page (or in its row's **More actions** menu). |
| **Waiting for video from Parallax** | The server isn't receiving video. Make sure its SRT port (UDP 8890) is reachable. |

## Chat

When you go live with X selected, Parallax opens X's chat page in an **X Chat** window and starts reading it. To open it at any other time, click **Read X Chat** in the Chat panel; the line beside it says whether chat is coming in. Sign in to X there the first time; Parallax remembers it. X comments then show up in the Chat panel along with Twitch and YouTube, and you can put them on stream the same way.

- You can close the window. Parallax keeps reading chat until you quit.
- Until your broadcast starts, the window says "Waiting for the broadcast" and checks every 30 seconds.
- Replies from Parallax's chat box go to X too (pick **X** or **All** next to the box). Parallax types them into the X Chat window and clicks Send, so they post as you.
- This depends on how X's page is built, so it can break when X changes it.
