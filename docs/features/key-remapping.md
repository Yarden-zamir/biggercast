# Key Remapping

Open **Key Remapping** under **Features** in Settings or use `tinycast://settings/key-remapping`.
Click **Add Remap**. Click the first **Record Hotkey** field and press the physical key.
Click the second field and press the key it should send. Each field takes one key, including
left or right Command, Control, Option and Shift. Use the arrow menu for Escape or a key
your keyboard lacks, such as F17. Choose the keyboards and click **Add Remap** to save.
Cancel discards the draft. Existing rows update when you record a replacement.

Tinycast pauses its mappings during recording so that pressing an already mapped key
records the original. Escape, clicking away or closing Settings ends capture. Tinycast
restores the mappings even if the Settings process disconnects.

## Tap or hold

A remap can send a second key while its key is held: Caps Lock can tap Escape and hold Left Control.
Open the menu of the key a remap sends, choose **Add Hold Key** and pick the key. **None** in that
field's menu makes it a plain remap again. In settings.json it is an optional `"hold"`:
`{"from": "capsLock", "to": "escape", "hold": "leftControl", "keyboards": "all"}`.

| What you do                                         | What is sent                                    |
| --------------------------------------------------- | ----------------------------------------------- |
| Release within 200 ms, nothing else pressed         | The tap key                                     |
| Keep it down longer                                 | The hold key, down until you release            |
| Click while it is down                              | The hold key at once                            |
| Press another key, source is not a typing key       | The hold key at once                            |
| Press and release another key inside a typing key   | The hold key, then that key                     |
| Release a typing key before the key pressed after it | The tap key, then the waiting keys in order  |
| Tap, then press again within 200 ms and hold        | The tap key goes down and repeats               |

Typing keys are letters, digits, punctuation and Space. Keys pressed after one wait until it is
decided, so fast rolling typing never becomes a chord. Scrolling decides nothing, because a trackpad
keeps scrolling after your fingers lift. A held modifier also applies to clicks, drags and scrolling.
Any other held key goes down once and up once.

Holding needs the Accessibility grant. Without it, inside a password field (Secure Input), and while
the Mac is asleep or locked, the key sends only its tap key. A Shift key that taps something else
therefore cannot type capitals in a password field.

Each tap-or-hold key borrows one key from F13 to F20. While it does, pressing that function key on
any keyboard acts like the tap-or-hold key. Print Screen, Scroll Lock and Pause on a PC keyboard count
as F13, F14 and F15.

## Invariants

- **`KeyRemapPlan` is the only thing that decides what a keyboard gets.** It resolves the list into
  one mapping per keyboard class and source key. A built-in or external remap overrides an
  all-keyboards remap for that class, whichever comes first. A destination equal to its source
  ("Unchanged") clears the key for that class. A second remap of the same key on the same keyboards
  is skipped and reported.
- **The Hyper Key's key is never remapped here.** `AppCore` reserves the key Hyper is set to and the
  key Hyper's own mapping still holds. `HyperKeyManager.onRemapChange` runs before Hyper writes and
  after it writes or restores, so key remaps step aside first and return last. Without that order,
  Hyper would journal a remap as the original and put it back after the remap was turned off.
  Remaps react only when the reserved keys change, not on each of Hyper's wake or retry passes.
- **Crash journals restore before anything writes.** The first `apply()` loads them, and Hyper's own
  cleanup runs before that, so neither owner journals the other's leftover as an original.
- **Each class and source key has its own `KeyboardRemapper` and journal**
  (`keyRemapRecovery.<class>.<usage>`). Every remapper restores only what it installed and keeps
  other entries, including Hyper's and other tools'. Turning remapping off, quitting, or another
  user's session coming to the front restores every original. A journal left by a crash is restored
  at the next launch, or when its keyboard comes back. A journal from an earlier boot is dropped,
  because HID mappings never survive a reboot.
- **Another Tinycast writes nothing.** `com.tinycast.key-remap.lock` works like Hyper's instance
  lock. The copy that cannot take it reports **Blocked**, names the holder and retries on the health
  ticker, which also rechecks a write that macOS accepted but had not shown yet. The two locks are
  separate, so a Dev build's Hyper Key and a release build's remap of the same key can still collide.
- **Karabiner's virtual keyboard is in neither class.** It carries keys Karabiner has already
  remapped. Karabiner seizes the keyboards it manages, so a remap on them never reaches an app.
  Settings says so while the virtual keyboard is present and the list has a remap.
- **A carrier is mapped only while a live tap turns it into a key.** HID mappings cannot tell a tap from
  a hold, so `KeyRemapPlan` maps the source to a carrier and `TapOrHoldTap` replaces it.
  `KeyRemapManager.apply()` starts the tap before it maps a carrier and stops it after the last is
  gone. When `TapOrHoldController` reports a blocker, `sendingTapsOnly()` maps the source straight to
  its tap key. A one-second check notices a tap macOS removed.
- **A carrier is unused on every keyboard.** The tap sees key codes, not keyboards. A carrier is never a
  remap's source, tap or hold key, a key a Tinycast shortcut uses, or F18 while Caps Lock is the Hyper
  Key. Only F13 to F20 qualify: in Apple's IOHIDFamily table, F21 to F24 have no key code, and Print
  Screen shares F13's. F20 goes first, and F15 and F14 last because macOS can use them for brightness.
  Two remaps share a carrier only when source, tap and hold are all equal.
- **Output keeps the order of input.** A timer or the main actor has no proxy, so it posts at the entry
  and the event passes this tap again. While one is on its way, `TapOrHoldTap` sends everything after it
  the same way; otherwise a release would overtake its press and leave a modifier down.
  Clicks still pass directly. A lone-modifier shortcut or a Hyper quick press in those few
  milliseconds can be missed, but none runs by mistake.
- **`TapOrHoldEngine` decides and holds the only record of what is down.** Pause, Secure Input, a
  settings change, a disabled tap and quit all go through `reset()`, which releases it. A second press
  without a release also ends the first. Posts happen under the tap's lock, so a release never
  overtakes its press.
- **Posted events carry the tap's own tag, not the Hyper Key's.** `TapOrHoldTap` skips them, while the
  Hyper Key, F-key passthrough and snippets treat them as typed keys. With Hyper's tag, holding Hyper
  and pressing a tap-or-hold key would lose the chord. Keys another process posts pass unchanged.
- **The switch is a capability; the list is not.** `keyRemappingEnabled` stays out of backups and
  settings.json, so an import never starts rewriting keys. The list travels in both, as
  `keyRemaps` and `hyperKey.keyRemaps`, and stays off iCloud Sync because keyboards differ per Mac.
- **Remaps stay inside `Features/KeyRemapping/`.** They reuse `KeyboardRemapper`, `HIDEventSystem`
  and `RemapInstanceLock` from Hot Keys without changing what the Hyper Key does.

## Keys

`RemapKey.all` lists every key a remap can name, with a stable id for storage and its HID usage.
It covers the side-specific modifiers, Caps Lock, F1 to F24, letters, digits, punctuation, navigation
keys, Print Screen and Menu. On Apple's ISO keyboards, the key left of 1 is `section` (§, usage
`0x64`) and the key beside Left Shift is `grave`.

**Globe (fn)** is a source only, on keyboards that report it as Apple's top-case usage
(`0xFF00000003`). Other keyboards handle fn in their own firmware and never send it. macOS does
not treat a key remapped *to* that usage as Globe, so it is not offered as a destination.

A keyboard counts as built in when its HID service reports `Built-In`.

## Status

macOS can store all requested mappings while applying only some of them. Tinycast checks
the active keyboard filter for each connected device. **Check mappings** means at least
one mapping could not be verified. If you see **Open Input Monitoring**, allow Tinycast
in System Settings → Privacy & Security → Input Monitoring and reopen Tinycast.
Only Tinycast needs this grant.

The main app writes the mappings, so `KeyRemapManager.report` travels to Settings in
`MainAppStatus.keyRemapping`. A row shows the keyboards that carry its remap, **No matching keyboard
is connected**, or why it is skipped. Opening the pane re-reads the keyboards without writing to
any of them, so a key that another app has since remapped shows as taken over. Tinycast does not
poll, and it rewrites the key only when the list, the switch, the Hyper Key's keys or the session
change again. Conflicts show while the switch is off, before anything is written.

## Moving to another Mac

Settings → Backup carries the remap list, never the switch. On the new Mac, import the backup, check
each row against that Mac's keyboards, then turn **Remap keys** on. Rows name keyboard classes, not
devices, so a keyboard that reports different identifiers on another Mac needs no change.

## Recovery

- Turn **Remap keys** off, or quit Tinycast. Both restore every key Tinycast changed.
- After a crash, opening Tinycast again restores the keys from the journal. Until then, or until a
  restart, a tap-or-hold key sends its carrier and does nothing. Settings warns when the key types text.
- A restart clears every HID mapping on the Mac.
- As a last resort, `hidutil property --set '{"UserKeyMapping":[]}'` clears every keyboard's
  mappings, including other tools' and the Hyper Key's.
