# LinkedIn Live automation notes

Working notes for driving LinkedIn's pages from Parallax the way `XLiveStudio` and `XChatReader` drive X's. Everything here was seen signed in on a personal profile with LinkedIn Live access, in a Chromium browser, unless marked **(docs)** or **(unseen)**. Parallax runs WebKit; the dry runs in the log below passed there too.

## The flow

1. Every stream is scheduled first. There is no "go live now": `linkedin.com/video/golive/now/` redirects to the schedule form at `/video/golive/later/` when no stream is ready.
2. Scheduling publishes an event (`linkedin.com/events/<id>/`) and a post. The form warns: "Once scheduled, you won't be able to edit or remove your stream details."
3. Stream settings open one hour before the scheduled start. **(unseen)**
4. **(docs)** In the event's **Media Studio**: under **Stream key** pick the key type, click **Get key**, copy **Ingest URL** and **Stream key**, start sending video, wait for the preview, click **Go live** (upper right). To finish, click **End live**, then stop sending video.

## Limits (docs)

- Go live from 15 minutes before the scheduled time until 2 hours after it. After that the event is cancelled.
- Preview lasts 10 minutes on an unverified profile or Page (2 hours on a verified Page), so click **Go live** within 10 minutes of sending video.
- A profile gets a new stream key per event. Persistent keys are for Pages only, so Parallax must read the key from the page each time.
- If the key expires before going live, **Generate key** makes a new one.
- RTMP and RTMPS are both accepted. H.264, AAC, 30 fps max, 2 s keyframes, 6 Mbps max (vendor guide, not LinkedIn).
- Test events ("This is a test event") exist only for Pages. A profile's **Create an event** form has no such checkbox.

## Pages

| Page | URL | Built with |
|---|---|---|
| Schedule form | `/video/golive/later/` | Ember; element ids like `ember32` change per load |
| Manage streams | `/video/golive/manage/` | Ember |
| Stream settings and preview | `/video/golive/prepare/urn:li:fsd_scheduledLiveVideo:<id>/`, then `…/preview/<asset>` after **Get URL** | Ember |
| Live page | `/video/golive/now/streaming/urn:li:ugcPost:<post>/` | Ember |
| Event (video, post, comments) | `/events/<id>/` | Newer UI; class names are obfuscated, use `componentkey` and `data-testid` |

## Schedule form (`/video/golive/later/`)

| Control | How to find it |
|---|---|
| Posting as | `button` whose `aria-label` starts "Toggle who you are posting as" |
| Visibility | `button` whose `aria-label` starts "Post visibility options" (default: Anyone) |
| Post text | `div.ql-editor[contenteditable]`, `aria-label="Text editor for creating content"` (Quill) |
| Title | `input[placeholder="Add a descriptive title for your stream"]`, 75 characters max, required |
| Date | `input[name="artdeco-date"]`, placeholder `mm/dd/yyyy` |
| Time | `input[name="timepicker"]`, `aria-label="Select start time"`, a typeahead; **Expand timepicker** button beside it |
| Image | `input#video-scheduled-live__add-announcement-image-input` (`type=file`; gif, jpeg, png, webp) |
| Submit | `button` with text "Schedule stream", disabled until the title is filled |

Defaults: today's date and the next round start time. Times are in the browser's time zone.

Filling it in by script (tried 2026-12-01; check each against the preview line "Live on LinkedIn · December 2, 10:00 AM"):

- **Title:** set it with the native setter plus `input` and `change` (the counter moves to `32/75`), then dispatch a bubbling `focusout` on the box. The form only takes the title on `focusout`; without it the preview shows no title and **Schedule stream** stays disabled. (`box.blur()` isn't enough when the page doesn't have focus.)
- **Post text:** required; **Schedule stream** stays disabled without it. Use the Quill instance at `editor.parentElement.__quill`: `quill.setText(text + '\n', 'user')`. Blank lines between paragraphs survive. (`document.execCommand('insertText')` per line with `insertParagraph` between also fills the editor, if the caret is moved to the end before each call.)
- **Getting the form to notice the post text:** after `setText`, `LinkedInLiveStudioScript` dispatches synthetic `input`, `keydown`, `keypress`, `keyup` and `focusout` on the editor, and the preview then shows the text. Whether all of those are needed hasn't been narrowed down.
- **Preview card:** once the form has registered them, it shows the post text, "Live tomorrow · 10:00 AM", the image, the title and the date line. Read it back to confirm before scheduling.
- **Date:** works. Set the value with the native setter (as `XLiveStudioScript` does for the title), dispatch `input` and `change`, then a `keydown` Enter and blur. Format `12/2/2026`. The preview only updates after the Enter and blur.
- **Time:** only quarter hours, written `04:45 PM`. The next quarter hour is accepted even when it's five minutes away (4:45 PM at 4:39 PM enabled **Schedule stream**; 4:30 PM didn't). Whether LinkedIn's server also accepts a start that soon is **(unseen)**. Setting the value alone does **not** work; the box shows the time but the preview keeps the old one. Set the value (`10:00 AM`), dispatch `input`, wait for the suggestion `li.artdeco-typeahead__result.timepicker__typeahead-result[role=option]` with the same text, and send it `mousedown`, `mouseup`, `click`.
- **Image:** works, the same way `XLiveStudioScript` does it. Decode the base64 bytes, wrap them in a `File` (`thumbnail.jpg`, `image/jpeg`), put it in a `DataTransfer`, assign `input.files`, dispatch `input` and `change`. A 916 KB 1920×1080 JPEG went in unchanged. Afterward that file input is gone from the page, replaced by `input#video-scheduled-live__change-announcement-image-input` with a **Change image** label (a `label`, not a `button`) and a **Remove** button, and the preview shows the picture. Nothing is uploaded yet (no requests in the next 6 seconds), so the upload happens at **Schedule stream**.
- **Gotchas:**
  - A date and time in the past disables **Schedule stream**, and the preview says "Live video cancelled".
  - If the date box already holds the value (the browser restores it after going back), setting the same value changes nothing and the form keeps its old date. Clear the box first, then set it.
  - After the scripted steps, the post box was stuck showing its "Drag your files here" overlay (`.media-modifiers-drag-and-drop__window--dragover`). It looks wrong but the form was complete and the preview correct. Synthetic `dragleave` and `dragend` didn't clear it. Cause unknown.
  - The page's Content Security Policy only lets scripts fetch from LinkedIn's own hosts. Parallax passes the image bytes in as a script argument, so that doesn't matter there.

### Clicking Schedule stream

`button.click()` from a script works; no confirmation dialog. In order:

1. `POST /voyager/api/voyagerVideoDashMediaUploadMetadata?action=upload` → 200 (the image upload starts here, not when it's attached).
2. `POST /voyager/api/voyagerVideoDashScheduledLive?announcementImageUrn=…` → 201, empty body.
3. The app routes to `/video/golive/manage/` without a full page load.

The table shown right after the redirect did **not** list the new stream; a reload did. To find the new stream, reload Manage streams and look for the row with the title, or read the page's embedded `voyagerVideoDashScheduledLive` data: the entry has `state: "PRE_LIVE"`, `entityUrn: urn:li:fsd_scheduledLiveVideo:<id>`, `ugcPostUrn`, and (via `*events`) `urn:li:fsd_professionalEvent:<event id>` for `linkedin.com/events/<event id>/`.

Don't run a long polling script across the click: the page transition stalled one for 45 seconds. Click, then check the page in a separate call.

## Stream settings (`/video/golive/prepare/urn:li:fsd_scheduledLiveVideo:<id>/`)

Reached from the stream's row in Manage streams via **Prepare to go live**, or directly by URL. It opened 17 hours before the start, so the "1 hour before" message on the schedule form is not enforced here. What **Get URL** does that early is **(unseen)**.

| Control | How to find it |
|---|---|
| Go live | topbar `button` with text "Go live"; disabled until LinkedIn has video |
| Back | `button[aria-label="Back to Manage streams"]` |
| Tabs | `button.artdeco-tab` with text "Stream settings", "Stream health", "Analytics" |
| Region | `select#video-stream-setting__select`; values `WEST_US`, `EAST_US_NORTH`, `EAST_US_SOUTH`, `SOUTH_CENTRAL_US`, `CENTRAL_US`, `NORTH_EUROPE`, `WEST_EUROPE`, `SOUTH_AMERICA` |
| Get URL | `button.video-stream-setting__button` with text "Get URL"; disabled until a region is picked |
| Stream URL | `input#video-stream-setting__stream-url` (disabled, read its `value`) |
| Stream key | `input#video-stream-setting__stream-key` (disabled, read its `value`) |
| Copy buttons | `button[aria-label="Copy Stream URL"]`, `button[aria-label="Copy Stream Key"]` |

The page's own steps: pick a region, click **Get URL**, paste the URL and key into your software, start streaming to see a preview, click **Go live**. A notice says: "The preview window for a live stream has been temporarily restricted to 10 minutes, please start the stream when you are ready to go live."

The post's title field is shown here too, disabled.

## Going live and ending (`/video/golive/now/streaming/urn:li:ugcPost:<post>/`)

From LinkedIn's own page code (the `video-go-live` scripts the Live Studio pages load, read 2026-12-02), and the live page of a finished stream. Clicking through it on a live stream is **(unseen)**.

Clicking **Go live** on the settings page:

1. If the scheduled time is 5 to 15 minutes away, a dialog asks "Are you sure? You're going live earlier than scheduled.": **Yes, go live now** / **No**. Closer than 5 minutes, or late, there's no question. More than 15 minutes early, **Go live** stays off.
2. The page says "Going live, this may take a few seconds."
3. LinkedIn moves the window to the live page, a different address from the settings page. If it can't go live: "Oops, something went wrong. We had some trouble going live with your broadcast. Please try again." with a **Try Again** button.

**The settings page never has an end button.** Reloading it while live shows the idle settings again (**Go live** off). This is what broke ending on 2026-12-02: Parallax saw the window wasn't on the settings page, reloaded it, and looked there.

On the live page:

| Thing | How to find it |
|---|---|
| End button | `button.video-go-live__end-stream-button`, text "End stream", top bar. Disabled while LinkedIn is ending the stream |
| Its confirmation | A dialog titled "End broadcast": "Are you sure you want to end your live broadcast? Your broadcast will be available as a replay afterwards". Buttons **Yes** / **No** |
| Ended | `.video-live-author-view__end-card`: "Your broadcast has ended", **Copy link to video**, **Start a new stream**. The **End stream** button is still there afterward, so check for the card first |
| Couldn't end | "Oops, something went wrong. We had some trouble ending your broadcast. Please try again." |
| Also there | **Stream settings**, **Stream health**, **Analytics** tabs (viewers, duration, reactions, comments), and a side bar with the post and a comment box (`comments-comment-box…` classes, the older UI with readable class names) |

Getting back to the live page if the window left it: Manage streams shows **Return to live** on a live stream's row in place of **Prepare to go live**. `LinkedInLiveStudio.endLive` doesn't count on where the window is. It ends on the live page if the window is on it, otherwise loads the page Go live moved to, and otherwise (for example Parallax restarted mid-stream) goes through **Return to live**. A page that says "Your broadcast has ended" only counts if it's the page Go live moved to: an old stream's live page says so too, and still has an **End stream** button. A late stream's **Prepare to go live** first shows "Running late… you can go live up to 2 hours after your scheduled time": **Okay**.

The settings page's preview also has **End preview** ("End preview?": **Yes, end preview**), "The preview has ended" and **Start a new preview**.

## Manage streams (`/video/golive/manage/`)

A table of past, current and future streams: picture, title, scheduled time, posting as, controls. Each row has **Delete event** (`button`, `aria-label="Delete event: <title>"`) and **View event** (`a`, `aria-label="View Event: <title>"`). Status labels seen: "Previously live", "Cancelled".

An upcoming stream's row reads "Live tomorrow · 10:00 AM", then title, "Wednesday , December 2, 2026 at 10:00 AM", posting as. Its controls are a **Prepare to go live** `button` (goes to the stream settings page) and a **More** menu (`button.artdeco-dropdown__trigger`, `aria-label="More actions for <title>"`) with **Edit post**, **View event**, **Cancel event**, **Delete event**.

The page's embedded data (`<code>` elements) has the same list from `voyagerVideoDashScheduledLive`: `title`, `scheduledAt`, `state` (`WAS_LIVE`, `EXPIRED` seen), `ugcPostUrn`, and the event's urn. `voyagerLivevideoDashLiveAuth` says whether the profile and each Page have Live access (`hasAccess`).

## Comments on the event page

Seen on a finished stream and on an upcoming one (which has the section, empty). Whether a live stream uses the same markup, and whether new comments appear without a reload, is **(unseen)**.

In a small window the post is below the fold, in a scrolling panel of the page's own (`window.scrollY` stays 0), and the comments section isn't in the page until it's scrolled to. `LinkedInChatScript` scrolls the post's comment tools into view until the section appears.

| Thing | How to find it |
|---|---|
| Comments section | `[componentkey^="commentsSectionContainer"]` |
| One comment | `[componentkey^="replaceableComment_urn:li:comment:"]`; the rest of the key is its id, `urn:li:comment:(ugcPost:<post>,<comment>)` |
| Author | first `a[href*="/in/"]` in the comment that has text; first line is the name |
| Text | `[data-testid="expandable-text-box"]` |
| Sort | `[role=button]` with text "Most relevant". Clicking it opens `[role=menuitem]`s "Most relevant" and "Most recent" ("See all comments, the most recent comments are first"); clicking the second switches |
| Load more | `[componentkey*="replaceableLoadMoreComments"]` |
| Comment box | `[componentkey^="commentBox-"]`, a `div.tiptap.ProseMirror[role=textbox]`, `aria-label="Text editor for creating comment"`. On a post with no comments it isn't there until the post's `button[aria-label="Comment"]` is clicked, and then takes a second or two |
| Typing in it | The box's Tiptap editor is at `box.editor`: `editor.commands.insertContent({ type: 'text', text })`, `editor.commands.clearContent(true)`. `document.execCommand('insertText')` also works in Chromium |
| Posting | A `button` with text "Comment" appears in the box's container once there's text. Clicking it is **(untested)** |
| Author's name | the picture's `alt`, "View <name>’s profile"; the comment's first lines also hold badges ("Verified Profile", "1st", "Author") |
| The stream's author | a leaf element with text "Author" |

## Not seen yet

- What **Get URL** returns in Parallax's log, whether it can be clicked again, and when the key expires.
- The new **Go live** and **End stream** steps on a live stream. They're written from LinkedIn's page code and pass against stand-in pages, but haven't clicked the real buttons.
- The "Media Studio" in LinkedIn's help pages. A profile's stream uses the Live Studio page above instead; Media Studio may be Pages only.
- Comments while live. On 2026-12-02 the event page showed different components during the stream (`eventLiveComments`, `eventLiveCommentsList`, `replaceableCommentTools`) and no `commentsSectionContainer`, so `LinkedInChatScript` found no comments. The live page's side bar may be the better place to read them.

## Log

- 2026-11-30: Read the schedule form, Manage streams, a past event page and LinkedIn's help pages. Opened and closed the profile's **Create an event** form to check for a test option. Nothing created, scheduled or posted.
- 2026-12-01: On the schedule form, set the date and time by script for a stream on December 2 at 10:00 AM. Tried to load the thumbnail from localhost; the page's CSP refused. Then filled the whole form by script on a fresh page: title, date, time, post text and the thumbnail (bytes carried into the page in `window.name`, a workaround only this test browser needed). **Schedule stream** enabled. With the go-ahead, clicked it by script: the stream "Rewriting all software in Rust!?" is scheduled on the profile for December 2 at 10:00 AM (Arizona). Opened its row's **More** menu and closed it, clicked **Prepare to go live**, and read the stream settings page. Did not pick a region or click **Get URL**. Then ran each of `LinkedInLiveStudioScript`'s scripts on the real pages as dry runs (in Chromium, not Parallax's WebKit): finding the stream in Manage streams, picking a region on its settings page (**Get URL** turned on; not clicked), finding **Go live** (off), and filling a blank schedule form with made-up details (not scheduled).
- 2026-12-01: Ran both dry runs in Parallax's own web view, signed in (`PARALLAX_DEBUG_LINKEDIN_DRY_RUN=1` and `=schedule`). The first found the stream from the page's embedded data, opened its settings, picked the region (**Get URL** on) and found **Go live** (off). The second filled a schedule form with made-up details and a thumbnail; **Schedule stream** turned on and wasn't clicked.
- 2026-12-01: Ran parallax-server locally with `LINKEDIN_ENABLED=1` and an ffmpeg RTMP listener standing in for LinkedIn. It listed the destination, reported "Parallax didn't get a stream URL and key from LinkedIn" when started without them, and with them relayed test video (H.264 and AAC arrived at the listener). The key never appeared in the server's log.
- 2026-12-01: Mapped the comment box and sort menu on event pages (typed one letter into the box and cleared it; nothing posted). Ran `LinkedInChatReader` in Parallax on a finished stream's page: it found both comments and switched the sort to "Most recent". Posting a comment and reading one as it arrives are untested.
- 2026-12-02: First real stream through Parallax ("Rewriting all software in Rust!?", about two hours). It went live on LinkedIn. **End Broadcast** failed with "Couldn't find the End live button", and the stream was ended by hand in Live Studio. The log's details were gone by then: steps were logged at info level, which macOS drops within minutes, so they're logged at notice level now. Afterward, read LinkedIn's `video-go-live` page scripts (`PARALLAX_DEBUG_LINKEDIN_INSPECT=<Live Studio URL>` lists them, and every button on the page; it clicks nothing) and the finished stream's live page. Rewrote go-live and end to match; see "Going live and ending".
- 2026-12-02: Changed End so it goes to the stream's live page instead of counting on the window being there (same for X; see [x-live-studio-notes.md](x-live-studio-notes.md)). Ran `PARALLAX_DEBUG_END_DRY_RUN` with nothing live: it loaded Manage streams and reported "LinkedIn's Manage streams shows no stream as live", clicking nothing.

