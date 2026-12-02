import Foundation
import ParallaxRemote

/// The scripts `LinkedInChatReader` runs in a LinkedIn stream's event page
/// (linkedin.com/events/<id>/), and what they report.
///
/// A LinkedIn stream's chat is the comments on its post, shown under the
/// video. The page's class names are scrambled, so comments are found by
/// their `componentkey`, which holds each comment's id. See
/// docs/linkedin-automation-notes.md.
enum LinkedInChatScript {
    static let handlerName = "parallaxLinkedInChat"

    /// What the script reports: whether the comments are on the page, or one comment.
    struct Report: Decodable {
        var ready: Bool?
        var comment: Comment?
        /// What the page looks like, every so often, for the log.
        var page: String?
    }

    struct Comment: Decodable {
        var id: String
        /// The end of the author's profile address.
        var handle: String
        var name: String
        var avatarURL: String?
        var text: String
        var isOwner: Bool
        /// Whether it was there when the page came up, not posted since.
        var initial: Bool

        var message: ChatMessage {
            // LinkedIn shows only "2m" and the like, so the time is when it was first seen.
            ChatMessage(id: "linkedin-\(id)", platform: .linkedin,
                        author: ChatAuthor(id: handle, displayName: name, avatarURL: avatarURL, isOwner: isOwner, isModerator: false),
                        text: text, timestamp: .now)
        }
    }

    /// Reports each comment once, on every change to the page and once a
    /// second. It also switches the comments from "Most relevant", which
    /// leaves some out, to "Most recent".
    static let source = #"""
    (() => {
      const post = (report) => window.webkit.messageHandlers.parallaxLinkedInChat.postMessage(report);
      const label = (el) => (el?.innerText ?? '').replace(/\s+/g, ' ').trim();
      const shown = (el) => el && el.getClientRects().length > 0;
      const prefix = 'replaceableComment_urn:li:comment:';
      const seen = new Set();
      let sectionSeenAt = null, sorting = false, scans = 0;

      const sortByRecent = async (section) => {
        const sort = [...section.querySelectorAll('[role=button]')].find((b) => label(b) === 'Most relevant');
        if (!sort || sorting) return;
        sorting = true;
        sort.click();
        for (let i = 0; i < 20; i++) {
          await new Promise((r) => setTimeout(r, 100));
          const recent = [...document.querySelectorAll('[role=menuitem]')].find((m) => shown(m) && label(m).startsWith('Most recent'));
          if (recent) { recent.click(); break; }
        }
        // Don't keep reopening the menu if the page won't switch.
        setTimeout(() => { sorting = false; }, 10000);
      };

      const scan = () => {
        const section = document.querySelector('[componentkey^="commentsSectionContainer"]');
        post({ ready: !!section });
        // Often while the comments are missing, now and then once they're there.
        if (scans++ % (section ? 120 : 15) === 0) {
            // Component names, without the random ids around them.
            const keys = new Set([...document.querySelectorAll('[componentkey]')]
              .map((e) => e.getAttribute('componentkey').replace(/^[A-Za-z0-9+\/=]{12,}-/, '').replace(/[^a-zA-Z].*/, '').slice(0, 28)));
            post({ page: `${location.pathname} "${document.title}" comments=${document.querySelectorAll(`[componentkey^="${prefix}"]`).length} `
              + `sort="${label([...(section ?? document).querySelectorAll('[role=button]')].find((b) => label(b).startsWith('Most ')))}" `
              + `scroll=${Math.round(window.scrollY)}/${document.documentElement.scrollHeight} window=${innerWidth}x${innerHeight} `
              + `keys=${[...keys].filter((k) => k.length > 4).slice(0, 30).join(',')}` });
        }
        if (!section) {
          // The post's comments load once you scroll down to them, in a panel of the page's own.
          (document.querySelector('[componentkey*="CommentBoxSlot"], [componentkey*="CommentTools"], button[aria-label="Comment"]')
            ?? document.querySelector('main')?.lastElementChild)?.scrollIntoView({ block: 'center' });
          return;
        }
        sectionSeenAt ??= performance.now();
        sortByRecent(section);
        for (const el of document.querySelectorAll(`[componentkey^="${prefix}"]`)) {
          const id = el.getAttribute('componentkey').slice(prefix.length);
          const body = el.querySelector('[data-testid="expandable-text-box"]');
          if (seen.has(id) || !body) continue;
          seen.add(id);
          const link = [...el.querySelectorAll('a[href*="/in/"], a[href*="/company/"]')].find((a) => label(a));
          const picture = el.querySelector('img');
          const name = picture?.alt.match(/^View (.+?)[’']s /)?.[1] ?? (link?.innerText ?? '').trim().split('\n')[0].trim();
          const handle = (link?.getAttribute('href') ?? '').split('?')[0].replace(/\/$/, '').split('/').pop();
          post({ comment: {
            id, handle: handle || name, name: name || 'LinkedIn member', avatarURL: picture?.src || null,
            text: (body.innerText ?? '').trim(),
            isOwner: [...el.querySelectorAll('span, p, div')].some((e) => !e.children.length && label(e) === 'Author'),
            // Comments load a moment after the section does.
            initial: performance.now() - sectionSeenAt < 5000,
          } });
        }
      };

      let pending = false;
      new MutationObserver(() => {
        if (pending) return;
        pending = true;
        setTimeout(() => { pending = false; scan(); }, 200);
      }).observe(document, { childList: true, subtree: true });
      setInterval(scan, 1000);
    })();
    """#

    /// Puts `text` (an argument) in the post's comment box and clicks
    /// Comment. Returns null once the box clears (LinkedIn took it),
    /// otherwise what went wrong.
    static let send = #"""
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const label = (el) => (el?.innerText ?? '').replace(/\s+/g, ' ').trim();
    const find = () => document.querySelector('[componentkey^="commentBox-"]');
    let box = find();
    if (!box) {
      // The box loads when you click the post's Comment button.
      document.querySelector('button[aria-label="Comment"]')?.click();
      for (let i = 0; i < 80 && !find(); i++) await sleep(100);
      box = find();
    }
    if (!box) return "LinkedIn's comment box isn't on the page.";
    // The box is a Tiptap editor, which takes text through its own commands.
    const editor = box.editor;
    if (!editor) return "LinkedIn's comment box has changed, so Parallax can't type in it.";
    editor.commands.clearContent(true);
    editor.commands.insertContent({ type: 'text', text });
    // The Comment button appears next to the box once there's text.
    const submit = () => {
      for (let wrap = box, i = 0; wrap && i < 8; wrap = wrap.parentElement, i++) {
        const button = [...wrap.querySelectorAll('button')].find((b) => label(b) === 'Comment');
        if (button) return button;
      }
      return null;
    };
    let button = submit();
    for (let i = 0; i < 20 && (!button || button.disabled); i++) {
      await sleep(100);
      button = submit();
    }
    if (!button || button.disabled) {
      editor.commands.clearContent(true);
      return "LinkedIn's Comment button didn't turn on.";
    }
    button.click();
    for (let i = 0; i < 50 && label(box); i++) await sleep(100);
    return label(box) ? "LinkedIn didn't take the comment; it's still in the LinkedIn Chat window." : null;
    """#
}
