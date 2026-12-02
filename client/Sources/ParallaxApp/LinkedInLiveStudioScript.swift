import Foundation

/// The scripts `LinkedInLiveStudio` runs in LinkedIn's Live Studio
/// (linkedin.com/video/golive/…) to do what you would by hand: schedule a
/// stream, get its Stream URL and Stream Key, click Go live, and end it.
///
/// How each control is found, and what was tried, is in
/// docs/linkedin-automation-notes.md. Each script returns `{problem, steps,
/// controls, …}`: `problem` is null when it got through, or what went wrong,
/// so you can finish by hand; `steps` is what it did and `controls` what it
/// could see last, for the log. Neither ever holds the stream key.
enum LinkedInLiveStudioScript {
    private static let helpers = #"""
    const steps = [];
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const shown = (el) => el && el.getClientRects().length > 0;
    const label = (el) => (el?.innerText ?? '').replace(/\s+/g, ' ').trim();
    const waitFor = async (what, find, seconds) => {
      for (const end = Date.now() + seconds * 1000; Date.now() < end; await sleep(100)) {
        const found = find();
        if (found) return found;
      }
      throw `Couldn't find ${what} on LinkedIn.`;
    };
    // The button whose text is `name`, on the page or in `root`.
    const button = (name, root = document) => [...root.querySelectorAll('button')]
      .filter((b) => shown(b) && label(b).toLowerCase() === name).pop();
    const enabled = (el) => el && !el.disabled && el.getAttribute('aria-disabled') !== 'true';
    const press = (what, el) => {
      el.click();
      steps.push(`clicked ${what}`);
    };
    // Set a text box the way typing does, so the page sees the change.
    const type = (box, value) => {
      box.focus();
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(box, value);
      for (const name of ['input', 'change']) box.dispatchEvent(new Event(name, { bubbles: true }));
    };
    const key = (el, name, key) => el.dispatchEvent(new KeyboardEvent(name, { key, bubbles: true }));
    const dialog = () => [...document.querySelectorAll('[role=dialog], [role=alertdialog]')].filter(shown).pop();
    // The buttons and fields in view (never their values), to see what changed on LinkedIn's side.
    const controls = () => [...document.querySelectorAll('main button, main select, main input, [role=dialog] button')]
      .filter(shown)
      .map((el) => [el.tagName.toLowerCase(), el.id && !el.id.startsWith('ember') ? `#${el.id}` : null,
                    el.getAttribute('aria-label') ?? label(el), el.placeholder, enabled(el) ? null : 'disabled']
        .filter(Boolean).join(' ').slice(0, 120))
      .slice(0, 60)
      .concat([`page ${location.href}: ${label(document.querySelector('main') ?? document.body).slice(0, 600)}`]);
    const failed = (problem) => ({ problem: typeof problem === 'string' ? problem : `LinkedIn script failed: ${problem}`,
                                   steps, controls: controls() });

    """#

    /// For the schedule form (`/video/golive/later/`). Arguments: `title`,
    /// `text` (the post; LinkedIn requires one), `thumbnail` (base64 JPEG, or
    /// empty for none), `date` ("12/2/2026") and `time` ("10:00 AM", on a
    /// quarter hour) in this Mac's time zone, `dryRun` (fill everything in
    /// but don't click Schedule stream).
    static let schedule = helpers + #"""
    try {
      const titleBox = await waitFor('the title box',
        () => document.querySelector('input[placeholder="Add a descriptive title for your stream"]'), 30);
      type(titleBox, title);
      // The form takes the title when the box loses focus.
      titleBox.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
      steps.push(`title "${titleBox.value}"`);

      // The box may already hold this date without the form knowing, so clear it first.
      const dateBox = await waitFor('the date box', () => document.querySelector('input[name="artdeco-date"]'), 5);
      type(dateBox, '');
      await sleep(200);
      type(dateBox, date);
      key(dateBox, 'keydown', 'Enter');
      dateBox.blur();
      dateBox.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
      await sleep(400);

      // The form only takes a time picked from its list.
      const timeBox = await waitFor('the time box', () => document.querySelector('input[name="timepicker"]'), 5);
      type(timeBox, '');
      await sleep(200);
      type(timeBox, time);
      const option = await waitFor(`${time} in the list of times`,
        () => [...document.querySelectorAll('li.timepicker__typeahead-result')].find((o) => label(o) === time), 5);
      for (const name of ['mousedown', 'mouseup', 'click']) {
        option.dispatchEvent(new MouseEvent(name, { bubbles: true, cancelable: true, view: window }));
      }
      await sleep(400);
      steps.push(`date ${dateBox.value}, time ${timeBox.value}`);

      const editor = await waitFor('the post box', () => document.querySelector('div.ql-editor'), 5);
      const quill = editor.parentElement.__quill;
      if (!quill) throw "Couldn't find the post box's editor on LinkedIn.";
      quill.focus();
      quill.setText(text + '\n', 'user');
      editor.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: ' ' }));
      for (const name of ['keydown', 'keypress', 'keyup']) key(editor, name, ' ');
      editor.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
      steps.push(`post text: ${quill.getText().trim().length} characters`);

      if (thumbnail) {
        const input = await waitFor('the image upload',
          () => document.querySelector('#video-scheduled-live__add-announcement-image-input'), 5);
        const bytes = Uint8Array.from(atob(thumbnail), (c) => c.charCodeAt(0));
        const files = new DataTransfer();
        files.items.add(new File([bytes], 'thumbnail.jpg', { type: 'image/jpeg' }));
        input.files = files.files;
        for (const name of ['input', 'change']) input.dispatchEvent(new Event(name, { bubbles: true }));
        // Once it's attached, the upload turns into one for changing the image.
        await waitFor('the attached image',
          () => document.querySelector('#video-scheduled-live__change-announcement-image-input') ?? button('remove'), 15);
        steps.push(`attached thumbnail (${bytes.length} bytes)`);
      }

      const schedule = await waitFor('an enabled Schedule stream button', () => {
        const b = button('schedule stream');
        return enabled(b) ? b : null;
      }, 10).catch(() => { throw "LinkedIn didn't accept the stream's details, so Schedule stream stayed off."; });
      const preview = [...document.querySelectorAll('main *')]
        .filter((el) => !el.children.length && label(el).startsWith('Live on LinkedIn')).map(label)[0];
      steps.push(`preview: ${preview}`);
      if (dryRun) {
        steps.push('dry run: Schedule stream is on, not clicking');
        return { problem: null, steps, controls: controls() };
      }
      press('Schedule stream', schedule);
      return { problem: null, steps, controls: [] };
    } catch (problem) {
      return failed(problem);
    }
    """#

    /// For Manage streams (`/video/golive/manage/`), freshly loaded. Returns
    /// `stream`: the upcoming stream to use, `{id, eventID, title,
    /// scheduledAt}`, or null if there's none. Arguments: `title` (preferred
    /// if several are upcoming), `hoursAhead` (how far off its start may be).
    ///
    /// The list comes from the data LinkedIn embeds in the page, which has
    /// the ids. If that's missing, it clicks the first Prepare to go live
    /// instead and returns `clickedPrepare`; the stream's id is then in the
    /// page's address.
    static let findStream = helpers + #"""
    try {
      await waitFor('the list of streams', () => document.querySelector('main table'), 30);
      const streams = new Map();
      for (const code of document.querySelectorAll('code')) {
        if (!code.textContent.includes('fsd_scheduledLiveVideo')) continue;
        let included;
        try { included = JSON.parse(code.textContent).included ?? []; } catch { continue; }
        for (const s of included) {
          if (s.state !== 'PRE_LIVE' || !(s.entityUrn ?? '').includes('fsd_scheduledLiveVideo')) continue;
          const events = included.find((i) => i.entityUrn === s['*events'])?.['*elements'] ?? [];
          const id = s.entityUrn.split(':').pop();
          streams.set(id, { id, eventID: events[0]?.split(':').pop() ?? null, title: s.title?.text ?? '', scheduledAt: s.scheduledAt });
        }
      }
      const upcoming = [...streams.values()];
      steps.push(`upcoming: ${upcoming.map((s) => `"${s.title}" ${new Date(s.scheduledAt).toLocaleString()}`).join('; ') || 'none'}`);
      const now = Date.now(), hour = 3600 * 1000;
      // LinkedIn cancels a stream two hours after its start time.
      const usable = upcoming.filter((s) => s.scheduledAt > now - 2 * hour && s.scheduledAt < now + hoursAhead * hour)
        .sort((a, b) => Math.abs(a.scheduledAt - now) - Math.abs(b.scheduledAt - now));
      const stream = usable.find((s) => title && s.title === title) ?? usable[0] ?? null;
      if (stream || upcoming.length) return { problem: null, steps, controls: [], stream };

      const prepare = button('prepare to go live');
      if (!prepare) return { problem: null, steps, controls: [], stream: null };
      press('Prepare to go live (no stream data in the page)', prepare);
      // Past its start time, LinkedIn says "Running late" first: "Okay".
      const okay = await waitFor('', () => button('okay', dialog() ?? document), 2).catch(() => null);
      if (okay) press('Okay (running late)', okay);
      return { problem: null, steps, controls: [], stream: null, clickedPrepare: true };
    } catch (problem) {
      return failed(problem);
    }
    """#

    /// For a stream's settings (`/video/golive/prepare/<urn>/`). Returns its
    /// `url` and `key`, clicking Get URL for `region` (e.g. "WEST_US") if
    /// they aren't there yet. A `dryRun` picks the region but doesn't click.
    static let getIngest = helpers + #"""
    try {
      const urlBox = await waitFor('the Stream URL box', () => document.querySelector('#video-stream-setting__stream-url'), 30);
      const keyBox = await waitFor('the Stream Key box', () => document.querySelector('#video-stream-setting__stream-key'), 5);
      if (!urlBox.value) {
        const select = await waitFor('the region list', () => document.querySelector('#video-stream-setting__select'), 5);
        if (![...select.options].some((o) => o.value === region)) {
          throw `LinkedIn doesn't list the region ${region} (it has ${[...select.options].map((o) => o.value).filter(Boolean).join(', ')}).`;
        }
        select.value = region;
        select.dispatchEvent(new Event('change', { bubbles: true }));
        steps.push(`picked region ${region}`);
        const get = await waitFor('an enabled Get URL button', () => {
          const b = button('get url');
          return enabled(b) ? b : null;
        }, 10);
        if (dryRun) {
          steps.push('dry run: Get URL is on, not clicking');
          return { problem: null, steps, controls: controls() };
        }
        press('Get URL', get);
        await waitFor('the stream URL', () => urlBox.value && keyBox.value, 30);
      } else {
        steps.push('the stream already has a URL');
      }
      steps.push(`stream URL ${urlBox.value}, key of ${keyBox.value.length} characters`);
      return { problem: null, steps, controls: [], url: urlBox.value, key: keyBox.value };
    } catch (problem) {
      return failed(problem);
    }
    """#

    /// For a stream's settings page, once video is on its way. Clicks Go
    /// live when LinkedIn turns it on (it waits `seconds` for that), and
    /// again if LinkedIn asks to confirm. A `dryRun` only reports the button.
    static let goLive = helpers + #"""
    try {
      const find = () => button('go live');
      if (dryRun) {
        const go = await waitFor('the Go live button', find, 15);
        steps.push(`dry run: found Go live (${enabled(go) ? 'on' : 'off'}), not clicking`);
        return { problem: null, steps, controls: controls() };
      }
      const go = await waitFor('an enabled Go live button', () => (enabled(find()) ? find() : null), seconds)
        .catch(() => { throw find() ? "LinkedIn kept Go live off. It turns on once LinkedIn has your video, from 15 minutes before the stream's start time."
                                    : "Couldn't find the Go live button on LinkedIn."; });
      press('Go live', go);
      const live = () => location.pathname.includes('/golive/now/streaming/');
      // Five to fifteen minutes early, LinkedIn asks "Are you sure?": "Yes, go live now" / "No".
      const early = await waitFor('', () => live() || button('yes, go live now', dialog() ?? document), 4).catch(() => null);
      if (early && early !== true) press('"Yes, go live now" (earlier than scheduled)', early);
      else steps.push(early ? 'live right away' : 'no confirmation asked');
      // LinkedIn says "Going live, this may take a few seconds", then moves
      // to the stream's live page, or offers Try Again if it couldn't.
      await waitFor('', () => live() || button('try again'), 40).catch(() => null);
      if (!live()) {
        throw button('try again') ? "LinkedIn had trouble going live. Click Try Again in Live Studio."
                                  : "Clicked Go live, but LinkedIn didn't show the stream as live. Check the Live Studio window.";
      }
      steps.push(`live at ${location.pathname}`);
      return { problem: null, steps, controls: controls(), live: location.href };
    } catch (problem) {
      return failed(problem);
    }
    """#

    /// For Manage streams, freshly loaded, when the window has left the
    /// live page: clicks the live stream's Return to live and waits for its
    /// live page.
    static let returnToLive = helpers + #"""
    try {
      await waitFor('the list of streams', () => document.querySelector('main table'), 30);
      const back = await waitFor('', () => button('return to live'), 5)
        .catch(() => { throw "LinkedIn's Manage streams shows no stream as live. It may have ended already."; });
      press('Return to live', back);
      await waitFor("the live stream's page", () => location.pathname.includes('/golive/now/streaming/'), 15);
      return { problem: null, steps, controls: [] };
    } catch (problem) {
      return failed(problem);
    }
    """#

    /// For a stream's live page (`/video/golive/now/streaming/<post>/`):
    /// clicks End stream, then Yes when LinkedIn asks "End broadcast", and
    /// waits for "Your broadcast has ended". Returns `missing` when this
    /// isn't a page to end the stream on, so another can be tried. The
    /// names are from LinkedIn's own page code. Arguments: `seconds` to look
    /// for End stream; `trustEnded`, whether a page that says the broadcast
    /// has ended is known to be this stream's (an old stream's page says so
    /// too, and still has an End stream button); `dryRun`, to find End
    /// stream and not click it.
    static let endLive = helpers + #"""
    const endCard = () => document.querySelector('.video-live-author-view__end-card');
    const endButton = () => document.querySelector('button.video-go-live__end-stream-button') ?? button('end stream');
    const trouble = () => (document.body.innerText ?? '').includes('trouble ending your broadcast');
    try {
      const found = await waitFor('', () => endCard() ?? (enabled(endButton()) ? endButton() : null), seconds).catch(() => null);
      if (!found || (found === endCard() && !trustEnded)) {
        return { problem: null, missing: true, steps, controls: controls() };
      }
      if (found === endCard()) {
        steps.push('LinkedIn says the broadcast has already ended');
        return { problem: null, steps, controls: controls() };
      }
      if (dryRun) {
        steps.push('dry run: found End stream, not clicking');
        return { problem: null, steps, controls: controls() };
      }
      press('End stream', found);
      const yes = await waitFor('the Yes button that confirms ending', () => {
        const y = button('yes', dialog() ?? document);
        return enabled(y) ? y : null;
      }, 8);
      press('Yes (End broadcast)', yes);
      await waitFor('', () => endCard() || trouble(), 30).catch(() => null);
      if (!endCard()) {
        throw trouble() ? "LinkedIn had trouble ending the stream. Click End stream in Live Studio."
                        : "Clicked End stream and Yes, but LinkedIn didn't say the broadcast ended. Check the Live Studio window.";
      }
      steps.push('LinkedIn says the broadcast has ended');
      return { problem: null, steps, controls: controls() };
    } catch (problem) {
      return failed(problem);
    }
    """#

    /// What's on a Live Studio page, for the log, to map a page that isn't
    /// automated yet: its address, each stream's state, every button, its
    /// Live Studio class names, and the scripts it loaded. Argument: `seconds` to let the page settle.
    static let inspect = helpers + #"""
    await sleep(seconds * 1000);
    steps.push(`at ${location.href} "${document.title}"`);
    const states = [...document.querySelectorAll('code')].flatMap((c) => [...(c.textContent ?? '').matchAll(/"state":"([A-Z_]+)"/g)].map((m) => m[1]));
    steps.push(`stream states: ${[...new Set(states)].join(', ') || 'none'}`);
    for (const el of [...document.querySelectorAll('button, [role=button], a[href*="golive"]')].filter(shown)) {
      steps.push(`el ${el.tagName.toLowerCase()}${el.id && !el.id.startsWith('ember') ? '#' + el.id : ''}.${String(el.className).slice(0, 90)} `
        + `"${label(el).slice(0, 60)}" aria="${el.getAttribute('aria-label') ?? ''}"${enabled(el) ? '' : ' disabled'}`);
    }
    const classes = new Set([...document.querySelectorAll('[class*="go-live"], [class*="live-author"], [class*="stream-"]')]
      .flatMap((el) => [...el.classList]).filter((c) => /go-live|live-author|stream-/.test(c)));
    steps.push(`classes: ${[...classes].slice(0, 60).join(' ')}`);
    const loaded = [...document.scripts].map((s) => s.src).concat(performance.getEntriesByType('resource').map((r) => r.name));
    for (const name of new Set(loaded)) {
      if (/\.js(\?|$)/.test(name) || name.includes('/sc/h/')) steps.push(`script ${name}`);
    }
    return { problem: null, steps, controls: controls() };
    """#
}
