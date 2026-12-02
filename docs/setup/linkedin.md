# LinkedIn setup

One-time setup, about 2 minutes. You need a running [`parallax-server`](../../server/README.md) and a LinkedIn profile with [LinkedIn Live access](https://www.linkedin.com/help/linkedin/answer/a568503).

LinkedIn's live API is for approved partners only, and every stream gets its own URL and key. So Parallax does what you would in LinkedIn's Live Studio, in a Parallax window: it schedules the stream, gets its URL and key for the server, and clicks **Go live** and **End stream**. It reads comments from the stream's own page (see [Chat](#chat)).

## 1. Turn LinkedIn on

In Parallax, open **Settings › Server**, turn on **LinkedIn**, and click **Save & Restart Server**.

Running the server yourself (**Another machine**)? Add to `server/.env` (or your host's environment) and restart it instead:

```
LINKEDIN_ENABLED=1
```

## 2. Sign in

In Parallax, click **Go Live**, then **LinkedIn Live Studio…** on the LinkedIn row. Sign in to LinkedIn in the window that opens. Parallax remembers it.

## 3. Go live

1. In the Go Live window, check **LinkedIn** and fill in **Title**, **LinkedIn post** (what the post announcing the stream says), and **Thumbnail** if you like. Pick the **LinkedIn region** nearest the server.
2. Click **Start Broadcast**. In the **LinkedIn Live Studio** window, Parallax:
   1. Looks in **Manage streams** for a stream of yours that starts within three hours (or started up to two hours ago), and uses it.
   2. Otherwise schedules a new one for the next quarter hour, with your title, post and thumbnail. This publishes the post, and LinkedIn doesn't let you edit it afterward.
   3. Opens the stream, picks your region, clicks **Get URL**, and gives the URL and key to the server.
   4. Clicks **Go live** once LinkedIn has your video, and **Yes, go live now** if LinkedIn asks because you're early. LinkedIn only shows a preview for 10 minutes, so this happens right away. LinkedIn then moves the window to the stream's live page.

The line under the window title says how it went. This adds up to half a minute before any platform starts, since the server can't begin until it has LinkedIn's key.

To announce a stream ahead of time, schedule it on LinkedIn yourself. Parallax uses it when you go live near its start time. LinkedIn lets a stream start from 15 minutes before its scheduled time until two hours after.

If a step fails, Parallax shows a warning on the LinkedIn row and posts a notification (click it to open Live Studio and finish by hand); the other platforms go live regardless. This depends on how LinkedIn's pages are built, so it can break when LinkedIn changes them. Each step is logged (Console app, subsystem `com.bddicken.parallax`, category `linkedin-live-studio`), including what was on the page when a step failed. To try it without publishing anything, launch a debug build with `PARALLAX_DEBUG_LINKEDIN_DRY_RUN=1` (uses a stream coming up in the next two days, short of **Get URL** and **Go live**) or `=schedule` (fills in the schedule form, short of **Schedule stream**). `PARALLAX_DEBUG_LINKEDIN_INSPECT=<Live Studio URL>` logs what's on a page without clicking anything. What's known about the pages is in [linkedin-automation-notes.md](../linkedin-automation-notes.md).

To finish, click **End Broadcast** in Parallax. On the stream's live page it clicks **End stream**, then **Yes**, waits for LinkedIn to say the broadcast has ended, and then stops the video. You can use the Live Studio window for anything else while you're live: when ending, Parallax goes back to the stream's live page by itself (through **Return to live** in Manage streams if it has to). To check this without ending anything, launch a debug build with `PARALLAX_DEBUG_END_DRY_RUN=linkedin`: it goes to where **End Broadcast** would and finds **End stream** without clicking it.

The default stream settings (1080p, 6 Mbps, 2 s keyframes) meet LinkedIn's limits.

## Troubleshooting

| Problem | Fix |
|---|---|
| LinkedIn isn't in the Go Live list | Turn on **LinkedIn** in Settings › Server and restart the server. |
| "You're not signed in to LinkedIn…" | Sign in in the LinkedIn Live Studio window, then start again. |
| **Error** on the LinkedIn row | Hover over it for the reason. "Parallax didn't get a stream URL and key" means the Live Studio step failed; see the warning under the row. |
| **Go live** stays off | LinkedIn isn't getting video, or the stream's start time is more than 15 minutes away. |
| "Clicked Go live, but LinkedIn didn't show the stream as live" | Look at the Live Studio window. If it still shows **Go live**, click it. |
| LinkedIn is still live after **End Broadcast** | Click the warning's notification, or **LinkedIn Live Studio…**, then **End stream** and **Yes**. If the window isn't on the live stream, **Manage streams** › **Return to live** gets there. |
| A second stream got scheduled | Parallax only reuses a stream that starts within three hours. Delete the extra one in **Manage streams** › **More**. |

## Chat

A LinkedIn stream's chat is the comments on its post. Once Parallax has found or scheduled your stream, it reads them from the stream's event page in a **LinkedIn Chat** window, and they show up in the Chat panel with the other platforms'. It starts by itself when you go live on LinkedIn; to open the window, click the Chat panel's pop-out button › **Read LinkedIn Chat in Parallax…**.

- You can close the window. Parallax keeps reading until you quit.
- Comments already on the post when the window first opens aren't shown, only ones posted after.
- Replies from Parallax's chat box go to LinkedIn too (pick **LinkedIn** or **All** next to the box). Parallax types them into the post's comment box and clicks **Comment**, so they post as you. **All** only includes LinkedIn while you're live there.
- The page also plays your stream. It stays paused, so it can't play back into the stream.
- If two minutes pass without a comment while you're live, Parallax reloads the page, in case LinkedIn isn't adding new ones by itself.
- This depends on how LinkedIn's page is built, so it can break when LinkedIn changes it. It's logged under category `linkedin-chat`. `PARALLAX_DEBUG_LINKEDIN_CHAT_URL=<event page>` in a debug build opens the window on any stream.
