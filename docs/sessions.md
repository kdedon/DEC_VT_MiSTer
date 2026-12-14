# Sessions and split screen

A session is one connection to a host, with its own screen, cursor and
settings. VT330, VT340 and VT420 run two, VT520 and VT525 four.

Before you start, give every port a session will use a working route in
the core's menu page **Comm setup** (**Comm1**, **Comm2**, **Comm3**), for
example **Network**. See [networking.md](networking.md).

Keys are PC keys: F3 is Set-Up (the terminal's settings screen), F4 the
session key.

| | VT330, VT340 | VT420 | VT520, VT525 |
|---|---|---|---|
| Switch session | F4 | F4 | F4, or Caps Lock + keypad 0 |
| Split screen | Ctrl+F4, left and right | Ctrl+F4, top and bottom | Ctrl+F4, or Ctrl + Caps Lock + keypad 0 |

## VT330 and VT340

1. F3, Global Set-Up. Set Terminal Comm Ports to `S1=Comm1, S2=Comm2` and
   Dual Terminal to enabled.
2. Back in the Set-Up Directory, Save Current Settings. F3 to leave.
3. F4 switches session. Ctrl+F4 shows both, left and right.

- Set-Up shows the active session's settings.
- With two sessions each has one graphics page instead of two.
- The mouse pointer moves only in the active session's window.
- The printer is on Comm3.

## VT420

1. F3, Global. On the comm item press Return until it reads
   `S1=Comm1,S2=Comm2`. It steps through `S1=Comm1`, `Sessions on Comm1`,
   `S1=Comm1,S2=Comm2`, `S1=Comm2,S2=Comm1`.
2. F3 to leave; the change applies then. The status line shows
   `Session 1`.
3. To keep it: F3, Save, F3, then F4, F3, Save (once per session). An NVR
   file from `tools/mknvr.py --model vt420` already has it.
4. F4 switches session; the status line shows `Session 1` or `Session 2`.
   Ctrl+F4 (hold Ctrl, tap F4) shows session 1 in the top half and
   session 2 in the bottom half.

With `S1=Comm1`, Comm2 is the printer port.

**Two sessions over one line.** `Sessions on Comm1` with **Enable
Sessions** in the Set-Up Directory runs both sessions over Comm1 (DEC
calls this TD/SMP). The host must support it: DEC's Session Support
Utility, or vt-netd with Comm1 on a Raw network line
([networking.md](networking.md#several-sessions-on-one-port)). Each
session asks `Service Name=` on first use; Return opens it.

Enable Sessions is only for this. With two lines it answers "Sessions not
enabled - Sessions not selected".

## VT520 and VT525

Factory setting: session 1 on comm1, session 2 on comm2, printer on comm3.

1. Open Set-Up: F3 as the first key after power-up, or Caps Lock + Print
   Screen.
2. Communication > Port select: give each session a port, or
   `session off`. Leave Set-Up.
3. Switch session: Caps Lock + keypad 0. Caps Lock + keypad 1-4 picks one
   directly.
4. Split: Ctrl + Caps Lock + keypad 0 toggles one or two windows.
   Ctrl+Shift+Up/Down moves the border. With Display > Auto resize on,
   two windows set 48 lines per screen.

F4 and Ctrl+F4 do the same only with the keyboard in VT Style
([keyboard.md](keyboard.md#vt510-vt520-vt525-pc-keyboard)). If F4 prints
`~` or reaches the host, the keyboard is in PC Style or only one session
has a port: use the Caps Lock keys and check Port select.

Two sessions on one port run over one line (TD/SMP) and need host support,
as on the VT420.
