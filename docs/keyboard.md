# Keyboard

## VT320, VT330, VT340, VT420: LK201 or LK401

The PC keyboard acts as a DEC LK201 or LK401. Choose with **Keyboard** in
the core's menu (default LK201); changing it restarts the terminal.

F3 is Set-Up, the terminal's settings screen. F4 is Data/Talk on the
VT420 and Switch Session on the VT330 and VT340.

**LK201**

![PC keyboard to LK201](img/keymap-lk201.png)

**LK401**

![PC keyboard to LK401](img/keymap-lk401.png)

**Win+F12** opens the MiSTer menu.

The PC keyboard's lights show the LK's: Caps Lock is Lock, Num Lock is
Compose, Scroll Lock is Hold Screen. Wait has no light.
The menu item **Keyboard LEDs** shows all four lights, Wait included, in
the bottom-right corner of the picture (VT320 to VT420).

### Options

| Menu item | Settings | What it does |
|---|---|---|
| Esc key | F11 (default), Ctrl-3 | Which PC key sends Esc |
| Fn key (F13-F20) | Right Ctrl (default), Right Win, Off | The key held to reach the keys a PC keyboard lacks (see the pictures) |

With Fn on Right Win, `key_menu_as_rgui=1` in `MiSTer.ini` makes the Menu
key Fn.

### LK401 extra keys

The LK401 is the keyboard the VT420 shipped with. Its extra keys work on
the VT420 only; on VT320, VT330 and VT340 they do nothing, as with a real
LK401.

| LK401 key | PC key |
|---|---|
| Right Compose | Right Alt |
| Left Alt Function | Left Win |
| Right Alt Function | Right Win |

- Both Compose keys start a compose sequence (Compose, a, e gives æ).
- Alt Function sends nothing to the host.
- With **Fn key** on Right Win, Right Win is Fn.

How the keyboards are modelled: [hardware.md](hardware.md).

## VT510, VT520, VT525: PC keyboard

These terminals take a PC keyboard themselves, so every key passes through
unchanged and the terminal decides what it does, as on the real unit. The
**Keyboard**, **Esc key** and **Fn key** items do not apply.

The keyboard starts in **PC Style**, the factory default:

| Function | PC Style (default) | VT Style |
|---|---|---|
| Set-Up | Caps Lock + Print Screen (also Alt + Print Screen) | F3 |
| Hold Screen | Scroll Lock | F1 |
| Print Screen | Print Screen | F2 |
| Break | Caps Lock + Pause | F5 |
| F1-F5 | Sent to the host | Local functions |

- **F3 as the first key after power-up always opens Set-Up.** After any
  other key, in PC Style, F3 goes to the host: use Caps Lock + Print
  Screen.
- Caps Lock + Num Lock switches between PC Style and VT Style; Save in
  Set-Up keeps the choice.
- Sessions (VT520, VT525): Caps Lock + keypad 0 switches session, Caps
  Lock + keypad 1-4 picks one, Ctrl + Caps Lock + keypad 0 splits the
  screen. In PC Style, F4 and Ctrl+F4 go to the host. See
  [sessions.md](sessions.md).
- Pause alone sends F15.
- The keyboard lights are the terminal's own. **Keyboard LEDs** shows them
  (Num, Caps, Scroll) in the bottom-right corner of the picture.
