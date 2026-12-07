# MouseHop

A menu bar app with keyboard shortcuts that move the mouse pointer and window focus between
displays, and move windows between them. Runs on Apple Silicon and Intel Macs.

## Install

1. Install Apple's command line tools, if you haven't already: `xcode-select --install`
2. In this folder, run:
   ```bash
   bash install.sh
   ```
   This builds the app, puts it in `/Applications` and opens it. Run it again to update.
3. When macOS asks, turn on **Accessibility** for MouseHop in System Settings › Privacy &
   Security › Accessibility. It's needed to focus and move windows.

To start MouseHop when you log in, turn on **Launch at login** in its menu bar menu.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌃⌥⌘1 … ⌃⌥⌘9 | Jump to display 1–9 |
| ⌃⌥⌘→ / ⌃⌥⌘← | Jump to the next / previous display |
| ⌃⌥⌘↓ | Leave a full-screen app for the nearest desktop on this display |
| ⌃⌥⇧⌘1 … ⌃⌥⇧⌘9 | Move the focused window to display 1–9 |
| ⌃⌥⇧⌘→ / ⌃⌥⇧⌘← | Move the focused window to the next / previous display |

Displays are numbered left to right. **Identify Displays** in the menu shows each display's
number on screen.

To change a shortcut, open **Settings…** from the menu bar icon, click the shortcut and press the
new keys. Digit shortcuts work from both the number row and the numeric keypad.

## Settings

- **After a jump, put the pointer at:** the center of the display (default), where it last was
  on that display, or the center of the window that gets focus.
- **Highlight the pointer after a jump:** shows a brief ring so the pointer is easy to find. Off
  by default.
- **Click after jumping:** makes one left click where the pointer lands, once you let go of the
  modifier keys.
- **Show the next full-screen app on the display it left:** when you move a full-screen window,
  the display it left switches to another full-screen app instead of the desktop.

## Notes

- A jump focuses the frontmost window on the target display. If that display has no windows,
  Finder becomes active, so your typing doesn't keep going to the other display.
- ⌃⌥⌘↓ is fastest with Mission Control's **Switch to Desktop N** shortcuts turned on (System
  Settings › Keyboard › Keyboard Shortcuts › Mission Control).
- `build.sh` signs the app with a certificate it creates on the first build and keeps in
  `~/Library/Keychains/MouseHop-signing.keychain-db`. Because the certificate stays the same,
  Accessibility access carries over when you rebuild. If you delete that file, you'll need to
  turn Accessibility on for MouseHop again after the next install.
