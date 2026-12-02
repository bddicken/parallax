# X Live Studio automation notes

Working notes for driving X's Live Studio (`studio.x.com/live`) from Parallax (`XLiveStudio`, `XLiveStudioScript`). From Live Studio's own page code (the `x-studio` scripts it loads, read 2026-12-02) and its pages as seen signed in, in Parallax's web view. Clicking **End livestream** on a live broadcast with the current script is **(unseen)**.

## Pages

| Page | URL |
|---|---|
| List of livestreams | `/live` |
| One broadcast | `/live/<broadcastId>` (also `/live/<broadcastId>/clips`) |
| Sources | `/live/sources` |

Signed out, every page redirects to `x.com/login`.

## The list (`/live`)

Headings **Live Now**, **Scheduled**, **Drafts**, **Past**, each followed by its rows (`[role=row]`). A heading only shows when it has rows. A row's title is a link to the broadcast's page; its source name links to `/live/sources`. Each row has a `button[aria-label="More actions"]`; for a live broadcast its menu has **End livestream**, for a finished one **Delete**.

`XLiveStudioScript.findBroadcast` takes the first row link after a heading and before the next. Checked on the real list with the **Past** heading (2026-12-02).

## Going live

**New Livestream** opens the form Parallax fills in. After **Go Live**, X shows "You're live!" and moves the window to the new broadcast's page, `/live/<broadcastId>`. Parallax remembers that address.

## A broadcast's page

Header buttons are named by `aria-label`; their text is hidden in a narrow window. Seen on a finished broadcast: **Copy URL**, **Copy embed code**, **Download recording**, **Create clip**, **Delete livestream**. The page plays the broadcast, muted.

| Thing | How to find it |
|---|---|
| End button | `button[aria-label="End livestream"]`, only while live. Reads "Ending..." and is disabled while X ends it |
| Its confirmation | "End livestream?": "This will stop the livestream. Viewers will no longer be able to watch." The confirm button also says **End livestream** |
| Ended | A "Livestream ended" notice, and the End button is gone |
| Couldn't end | A notice with X's reason, or "Failed to end livestream"; the button comes back |

A scheduled broadcast's page has **Go live** instead, with "Go live now? Go live immediately. The scheduled time is … away." Parallax doesn't schedule on X.

## Ending from Parallax

The window may be anywhere by the end of a stream, so `XLiveStudio.endBroadcast` doesn't count on it:

1. If the window is on the broadcast's page, look for **End livestream** there.
2. Otherwise, or if it isn't there, load the page Go Live moved to.
3. Otherwise (for example Parallax restarted mid-stream), load the list, find the broadcast under **Live Now**, and load its page.

It only moves on to the next step while nothing has been clicked.

## Log

- 2026-12-02: Read Live Studio's page code and inspected the list and a finished broadcast's page (`PARALLAX_DEBUG_X_INSPECT`, clicks nothing). Ran `PARALLAX_DEBUG_END_DRY_RUN` with nothing live: it loaded the list and reported "Live Studio shows no livestream as live". Three broadcasts have gone out through Parallax (Nov 18, Nov 24, Dec 2); whether the old End script or the video stopping ended them isn't known, because the log lines weren't kept. They're kept now.
