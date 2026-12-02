import Foundation

/// The scripts `XLiveStudio` runs in X's Live Studio (studio.x.com/live) to
/// start and end a broadcast the way you would by hand. Starting: New
/// Livestream, fill in the title, upload the thumbnail on the Thumbnail tab,
/// back to Details, Go Live. Ending: End, then confirm.
///
/// Live Studio's markup isn't documented, so buttons and tabs are found by
/// their visible text (or aria-label), and the title box by its label,
/// placeholder or name. Each returns `{problem, steps, controls}`: `problem`
/// is null when it clicked through, or what went wrong, so you can finish by
/// hand; `steps` is what it did and `controls` what it could see last, for
/// the log.
enum XLiveStudioScript {
    /// What both scripts use to find and click things.
    private static let helpers = """
    const steps = [];
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const shown = (el) => el && el.getClientRects().length > 0;
    const named = (el) => [el.getAttribute('aria-label'), el.innerText]
      .map((s) => (s ?? '').trim().toLowerCase());
    // The innermost clickable element whose text or label is `name`.
    const control = (root, name) => [...root.querySelectorAll('button, [role=button], [role=tab], a')]
      .filter((el) => shown(el) && named(el).includes(name))
      .pop();
    const enabled = (el) => !el.disabled && el.getAttribute('aria-disabled') !== 'true';
    const waitFor = async (what, find, seconds) => {
      for (const end = Date.now() + seconds * 1000; Date.now() < end; await sleep(100)) {
        const found = find();
        if (found) return found;
      }
      throw `Couldn't find ${what} in Live Studio.`;
    };
    const dialog = () => [...document.querySelectorAll('[role=dialog], [role=alertdialog], [aria-modal=true]')].filter(shown).pop();
    const click = async (what, root, name, seconds = 15) => {
      const el = await waitFor(what, () => {
        const el = control(root(), name);
        return el && enabled(el) ? el : null;
      }, seconds);
      el.click();
      steps.push(`clicked ${what}: ${el.tagName.toLowerCase()} "${named(el).filter(Boolean)[0]}"`);
      await sleep(300);
    };
    // The buttons, tabs and fields in view, to see what changed on X's side.
    const controls = () => [...(dialog() ?? document).querySelectorAll('button, [role=button], [role=tab], input, textarea, [contenteditable=true]')]
      .filter((el) => shown(el) || el.type === 'file')
      .map((el) => [el.tagName.toLowerCase(), el.getAttribute('role'), el.type, named(el).filter(Boolean)[0],
                    el.getAttribute('placeholder'), el.disabled || el.getAttribute('aria-disabled') === 'true' ? 'disabled' : null]
        .filter(Boolean).join(' '))
      .slice(0, 80)
      .concat(
        // Anything else that looks like the controls we want, however it's built.
        [...document.querySelectorAll('body *')]
          .filter((el) => shown(el) && /live|stream|new|create|thumbnail|title|details|end|stop/i.test(el.innerText ?? '')
                  && (el.innerText ?? '').trim().length < 40 && ![...el.children].some((c) => c.innerText === el.innerText))
          .map((el) => `text ${el.tagName.toLowerCase()} role=${el.getAttribute('role')} testid=${el.getAttribute('data-testid')} `
               + `cursor=${getComputedStyle(el).cursor} "${el.innerText.trim()}"`)
          .slice(0, 60),
        [...document.querySelectorAll('iframe')].map((f) => `iframe ${f.src} ${f.getClientRects().length ? 'shown' : 'hidden'}`),
        [`page ${document.readyState} ${location.href} main=${document.querySelector('main')?.innerText?.length ?? 'none'}`],
        [`page: ${(document.body.innerText ?? '').replace(/\\s+/g, ' ').slice(0, 1500)}`]);

    """

    /// Arguments: `title` (may be empty), `thumbnail` (base64 JPEG, or empty
    /// for none), `dryRun` (stop short of clicking Go Live).
    static let goLive = helpers + """
    try {
      await click('the New Livestream button', () => document, 'new livestream', 30);
      // Expected to be a popup; if it isn't, look on the whole page.
      const modal = await waitFor('the new livestream window', dialog, 5).catch(() => document);
      steps.push(modal === document ? 'no popup; using the page' : 'popup open');

      if (title) {
        const fields = [...modal.querySelectorAll('input:not([type=file]):not([type=checkbox]):not([type=radio]), textarea, [contenteditable=true]')]
          .filter(shown);
        const labeled = (el) => [el.getAttribute('aria-label'), el.getAttribute('placeholder'), el.getAttribute('name'),
                                 el.labels?.[0]?.innerText]
          .some((s) => (s ?? '').toLowerCase().includes('title'));
        const box = fields.find(labeled) ?? fields[0];
        if (!box) throw "Couldn't find the title box in Live Studio.";
        box.focus();
        if (box.isContentEditable) {
          document.execCommand('selectAll');
          document.execCommand('insertText', false, title);
        } else {
          // Set the value the way typing does, so React sees the change.
          Object.getOwnPropertyDescriptor(Object.getPrototypeOf(box), 'value').set.call(box, title);
          box.dispatchEvent(new Event('input', { bubbles: true }));
          box.dispatchEvent(new Event('change', { bubbles: true }));
        }
        steps.push(`title box ${box.tagName.toLowerCase()} now "${box.value ?? box.innerText}"`);
      }

      if (thumbnail) {
        await click('the Thumbnail tab', () => dialog() ?? document, 'thumbnail');
        const input = await waitFor('the thumbnail upload', () => (dialog() ?? document).querySelector('input[type=file]'), 10);
        const bytes = Uint8Array.from(atob(thumbnail), (c) => c.charCodeAt(0));
        const files = new DataTransfer();
        files.items.add(new File([bytes], 'thumbnail.jpg', { type: 'image/jpeg' }));
        const attachedAt = performance.now();
        input.files = files.files;
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
        steps.push(`attached thumbnail (${bytes.length} bytes)`);
        await sleep(500);
        const images = [...(dialog() ?? document).querySelectorAll('img')].filter(shown).map((i) => i.src.slice(0, 30));
        steps.push(`images in the popup: ${images.join(', ') || 'none'}`);
        // What X sent after the image was attached, to see whether and when it uploads.
        const requests = () => performance.getEntriesByType('resource')
          .filter((r) => r.startTime >= attachedAt && ['fetch', 'xmlhttprequest'].includes(r.initiatorType))
          .map((r) => `${r.name.replace(/\\?.*/, '').slice(0, 80)} ${Math.round(r.duration)}ms`);
        steps.push(`requests 0.5 s after attaching: ${requests().join('; ') || 'none'}`);
        if (dryRun) {
          await sleep(10000);
          steps.push(`requests 12 s after attaching: ${requests().join('; ') || 'none'}`);
        }
        await click('the Details tab', () => dialog() ?? document, 'details');
      }

      if (dryRun) {
        const go = await waitFor('the Go Live button', () => control(dialog() ?? document, 'go live'), 15);
        const titleBox = (dialog() ?? document).querySelector('input[placeholder="Enter a title..."]');
        steps.push(`dry run: title box says "${titleBox?.value}"`);
        steps.push(`dry run: found Go Live (${enabled(go) ? 'enabled' : 'disabled'}), not clicking`);
        return { problem: null, steps, controls: controls() };
      }
      // Go Live stays off until X gets video from your source.
      window.parallaxGoLiveAt = performance.now();
      await click('an enabled Go Live button', () => dialog() ?? document, 'go live', 60);
      return { problem: null, steps, controls: [] };
    } catch (problem) {
      return { problem: typeof problem === 'string' ? problem : `Live Studio script failed: ${problem}`,
               steps, controls: controls() };
    }
    """

    /// For a broadcast's own page (studio.x.com/live/<id>), where Go Live
    /// leaves the window. Clicks End livestream, then the same again in X's
    /// "End livestream?" question, and waits for the button to go away.
    /// Arguments: `seconds` to look for the button, since the page may still
    /// be loading; `dryRun`, to find it and not click. The names are from
    /// Live Studio's own page code; the older guesses stay in case X
    /// rewords it.
    static let endBroadcast = helpers + """
    const ends = ['end livestream', 'end live stream', 'end broadcast', 'end stream', 'end live', 'end',
                  'stop livestream', 'stop broadcast', 'stop streaming'];
    const confirms = [...ends, 'yes, end', 'end now', 'yes', 'confirm'];
    const any = (root, names) => names.map((n) => control(root, n)).find((el) => el && enabled(el));
    const press = (what, el) => {
      el.click();
      steps.push(`clicked ${what}: ${el.tagName.toLowerCase()} "${named(el).filter(Boolean)[0]}"`);
    };
    try {
      const end = await waitFor('the End livestream button', () => any(dialog() ?? document, ends), seconds);
      if (dryRun) {
        steps.push(`dry run: found the End button "${named(end).filter(Boolean)[0]}", not clicking`);
        return { problem: null, steps, controls: [] };
      }
      const before = dialog();
      press('the End button', end);
      // X asks whether you're sure; with no question, the click did it.
      const ask = await waitFor('the confirmation', () => { const d = dialog(); return d && d !== before ? d : null; }, 4)
        .catch(() => null);
      // If the question isn't marked as a dialog, its button is still the last one with the name.
      const confirm = ask ? await waitFor('the confirm button', () => any(ask, confirms), 5)
        : [control(document, 'end livestream')].find((el) => el && el !== end && enabled(el));
      if (confirm) press('the confirmation', confirm);
      else steps.push('no confirmation asked');
      // The button says "Ending..." and goes away once X has ended it. If
      // X couldn't, it comes back.
      const still = () => control(document, 'end livestream') ?? control(document, 'ending...');
      await waitFor('', () => !still(), 20).catch(() => null);
      if (still()) throw "Clicked End livestream, but X still shows the livestream as live. Check the Live Studio window.";
      steps.push('X no longer offers End livestream');
      return { problem: null, steps, controls: controls() };
    } catch (problem) {
      return { problem: typeof problem === 'string' ? problem : `Live Studio script failed: ${problem}`,
               steps, controls: controls() };
    }
    """

    /// For Live Studio's list (studio.x.com/live), freshly loaded. Returns
    /// `href`: the page of the first broadcast under the heading `section`
    /// ("live now" to find the one to end), or null if there's none. The
    /// list has the headings Live Now, Scheduled, Drafts and Past, each
    /// followed by its rows; a row's title links to the broadcast's page.
    /// Argument: `seconds` to wait for the list. Clicks nothing.
    static let findBroadcast = helpers + """
    try {
      await waitFor('the list of livestreams', () => document.querySelector('[role=row]'), seconds);
      await sleep(500);
      const text = (el) => (el.innerText ?? '').trim().toLowerCase();
      const follows = (a, b) => !!(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);
      const heads = [...document.querySelectorAll('body *')]
        .filter((el) => shown(el) && ['live now', 'scheduled', 'drafts', 'past'].includes(text(el))
                && ![...el.children].some((c) => text(c) === text(el)));
      const start = heads.find((h) => text(h) === section);
      const next = start && heads.find((h) => text(h) !== section && follows(start, h));
      const link = start && [...document.querySelectorAll('[role=row] a[href]')]
        .filter((a) => /\\/live\\/[^/]+\\/?$/.test(new URL(a.href).pathname) && !/\\/sources\\/?$/.test(new URL(a.href).pathname))
        .find((a) => follows(start, a) && (!next || follows(a, next)));
      steps.push(`headings: ${heads.map(text).join(', ') || 'none'}; ${section}: ${link ? link.href : 'nothing'}`);
      return { problem: null, steps, controls: link ? [] : controls(), href: link?.href ?? null };
    } catch (problem) {
      return { problem: typeof problem === 'string' ? problem : `Live Studio script failed: ${problem}`,
               steps, controls: controls() };
    }
    """

    /// What the page sent since `goLive` started waiting to click Go Live,
    /// for the log: X uploads the thumbnail then, not when it's attached.
    static let requestsSinceGoLive = """
    return performance.getEntriesByType('resource')
      .filter((r) => r.startTime >= (window.parallaxGoLiveAt ?? Infinity) && ['fetch', 'xmlhttprequest'].includes(r.initiatorType))
      .map((r) => `${r.name.replace(/\\?.*/, '').slice(0, 80)} ${Math.round(r.duration)}ms`);
    """

    /// What's on a Live Studio page, for the log, to map a page that isn't
    /// automated yet: its address, what's in view, and the scripts it
    /// loaded. Argument: `seconds` to let the page settle. Clicks nothing.
    static let inspect = helpers + """
    await sleep(seconds * 1000);
    steps.push(`at ${location.href} "${document.title}"`);
    const loaded = [...document.scripts].map((s) => s.src).concat(performance.getEntriesByType('resource').map((r) => r.name));
    for (const name of new Set(loaded)) {
      if (/\\.js(\\?|$)/.test(name)) steps.push(`script ${name}`);
    }
    return { problem: null, steps, controls: controls() };
    """
}
