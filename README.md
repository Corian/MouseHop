# MouseHop

Keyboard shortcuts that move the mouse pointer and window focus between displays. It's a
universal (Apple Silicon + Intel) replacement for CatchMouse that lives in the menu bar.

## Build and install

```bash
cd MouseHop
bash build.sh                      # needs Xcode Command Line Tools: xcode-select --install
mv MouseHop.app /Applications/
open /Applications/MouseHop.app
```

On first launch, macOS asks for **Accessibility** access. Turn it on under System Settings ›
Privacy & Security › Accessibility. Without it the pointer still moves, but windows on the
other display may not get focus. "Launch at login" is in the menu bar menu (macOS 13+).

`build.sh` signs the app with a self-signed certificate it makes on the first build (kept in
its own keychain, `~/Library/Keychains/MouseHop-signing.keychain-db`), so Accessibility access
carries over when you rebuild. If you delete that keychain, the next build makes a new
certificate: remove MouseHop from the Accessibility list and add it again once.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌃⌥⌘1 … ⌃⌥⌘9 | Jump to display 1–9 (numbered left to right) |
| ⌃⌥⌘→ / ⌃⌥⌘← | Next / previous display |
| ⌃⌥⌘↓ | Leave a full-screen app for the nearest desktop on the display under the pointer |
| ⌃⌥⇧⌘1 … ⌃⌥⇧⌘9 | Move the focused window to display 1–9 |
| ⌃⌥⇧⌘→ / ⌃⌥⇧⌘← | Move the focused window to the next / previous display |

On a jump, the pointer moves to the center of the target display and the frontmost window on
that display gets focus. Turn on **Click after jumping** (in the menu or the Shortcuts window)
to also make one left click there. The click happens once you release the shortcut's modifier
keys, so it isn't read as a ⌘-click or ⌃-click.

**Desktop on this display** (⌃⌥⌘↓) switches the display under the pointer from a full-screen
app to its nearest desktop Space (the left one on a tie). It tries these in order:

1. Mission Control's **Switch to Desktop N** shortcut (⌃1 … ⌃9). One transition. These are off
   by default: turn them on in System Settings › Keyboard › Keyboard Shortcuts › Mission Control.
2. Bringing forward a window that's on that desktop. One transition, but it needs a window there
   from an app that isn't also in the full-screen Space.
3. Pressing **Move left/right a space** (⌃← / ⌃→) once per Space in between. This one is slow
   when several full-screen apps are in the way.

Moving a window keeps its position relative to the display. A window that fills its display
fills the new one too. A native full-screen window leaves full screen, moves, and goes full
screen again on the new display, which takes about a second. The display it left then switches
to the nearest other full-screen app on that display (the one to the left on a tie), if it has
one, and focus goes back to the moved window. This adds about 1–2 seconds after the move. Turn
it off in the Shortcuts window or under **Move focused window to** in the menu. The pointer
follows the window.
Moving windows needs Accessibility access.

`build.sh` builds for your Mac's chip. For a universal (Apple Silicon + Intel) build, run
`bash build.sh --universal`. That needs full Xcode, not just the Command Line Tools.

To change the keys, open **Shortcuts…** from the MouseHop menu bar icon (⌘, while the menu is
open). Click a shortcut, then press the new keys. Esc cancels, Delete clears, and **Reset to
Defaults** restores the table above. Changes take effect right away and are saved. A ⚠︎ next to
a shortcut means it couldn't be registered, usually because something else is using it.
A digit shortcut works from both the number row and the numeric keypad, because some keyboards
send keypad codes from their number row.
