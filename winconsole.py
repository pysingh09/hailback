"""Windows console backend helper (docs/TERMINAL.md). Standard library only (ctypes).

It attaches to the console of another process (an agent running in Windows Terminal or a console window) and
types text, presses keys, reads the visible screen or title, or sends Ctrl-C. It runs as its own short-lived
process (python winconsole.py ...), because attaching to a console affects the whole process and the server
must never lose its own.

  python winconsole.py type   <pid> <text | ->     type text (no Enter); "-" reads the text from stdin (UTF-8)
  python winconsole.py keys   <pid> <key> [...]    press keys: enter esc tab shift-tab up down left right space backspace 0-9
  python winconsole.py read   <pid> [lines]        print the last N lines of the visible screen (default: whole window)
  python winconsole.py title  <pid> [...]          print "pid<TAB>title" for each pid that has a console
  python winconsole.py ctrlc  <pid>                send Ctrl-C to the console's foreground programs
Exit code 0 on success; errors go to stderr.
"""
import sys, time

if sys.platform != "win32":  # importable everywhere (for tests and the server), usable only on Windows
    raise ImportError("winconsole is Windows-only")

import ctypes
from ctypes import wintypes as W

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
u32 = ctypes.WinDLL("user32", use_last_error=True)

GENERIC_READ, GENERIC_WRITE = 0x80000000, 0x40000000
FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING = 1, 2, 3
INVALID_HANDLE = ctypes.c_void_p(-1).value
KEY_EVENT, SHIFT_PRESSED, LEFT_CTRL_PRESSED = 0x0001, 0x0010, 0x0008


class KEY_EVENT_RECORD(ctypes.Structure):
    _fields_ = [("bKeyDown", W.BOOL), ("wRepeatCount", W.WORD), ("wVirtualKeyCode", W.WORD),
                ("wVirtualScanCode", W.WORD), ("uChar", W.WCHAR), ("dwControlKeyState", W.DWORD)]


class _EVENT(ctypes.Union):
    _fields_ = [("KeyEvent", KEY_EVENT_RECORD), ("_pad", ctypes.c_byte * 16)]


class INPUT_RECORD(ctypes.Structure):
    _fields_ = [("EventType", W.WORD), ("Event", _EVENT)]


class COORD(ctypes.Structure):
    _fields_ = [("X", W.SHORT), ("Y", W.SHORT)]


class SMALL_RECT(ctypes.Structure):
    _fields_ = [("Left", W.SHORT), ("Top", W.SHORT), ("Right", W.SHORT), ("Bottom", W.SHORT)]


class CSBI(ctypes.Structure):
    _fields_ = [("dwSize", COORD), ("dwCursorPosition", COORD), ("wAttributes", W.WORD),
                ("srWindow", SMALL_RECT), ("dwMaximumWindowSize", COORD)]


k32.CreateFileW.restype = W.HANDLE
k32.CreateFileW.argtypes = [W.LPCWSTR, W.DWORD, W.DWORD, ctypes.c_void_p, W.DWORD, W.DWORD, W.HANDLE]
k32.WriteConsoleInputW.argtypes = [W.HANDLE, ctypes.POINTER(INPUT_RECORD), W.DWORD, ctypes.POINTER(W.DWORD)]
k32.ReadConsoleOutputCharacterW.argtypes = [W.HANDLE, W.LPWSTR, W.DWORD, COORD, ctypes.POINTER(W.DWORD)]
k32.GetConsoleScreenBufferInfo.argtypes = [W.HANDLE, ctypes.POINTER(CSBI)]
k32.GetConsoleTitleW.argtypes = [W.LPWSTR, W.DWORD]
k32.CloseHandle.argtypes = [W.HANDLE]
u32.VkKeyScanW.argtypes = [W.WCHAR]
u32.VkKeyScanW.restype = ctypes.c_short
u32.MapVirtualKeyW.argtypes = [W.UINT, W.UINT]

KEYS = {  # name -> (virtual key, character, control-key state)
    "enter": (0x0D, "\r", 0), "esc": (0x1B, "\x1b", 0), "tab": (0x09, "\t", 0), "shift-tab": (0x09, "\t", SHIFT_PRESSED),
    "space": (0x20, " ", 0), "backspace": (0x08, "\b", 0),
    "up": (0x26, "\0", 0), "down": (0x28, "\0", 0), "left": (0x25, "\0", 0), "right": (0x27, "\0", 0),
    **{str(d): (0x30 + d, str(d), 0) for d in range(10)},
}


def _fail(msg):
    raise OSError(f"{msg} (Windows error {ctypes.get_last_error()})")


def attach(pid):
    k32.FreeConsole()
    if not k32.AttachConsole(int(pid)):
        _fail(f"can't attach to the console of process {pid}")


def _open(name, write):
    h = k32.CreateFileW(name, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, None, OPEN_EXISTING, 0, None)
    if not h or h == INVALID_HANDLE:
        _fail(f"can't open {name}")
    return h


def _record(vk, ch, state, down):
    r = INPUT_RECORD()
    r.EventType = KEY_EVENT
    e = r.Event.KeyEvent
    e.bKeyDown, e.wRepeatCount, e.wVirtualKeyCode = bool(down), 1, vk
    e.wVirtualScanCode = u32.MapVirtualKeyW(vk, 0) if vk else 0
    e.uChar, e.dwControlKeyState = ch, state
    return r


def _write(records):
    h = _open("CONIN$", True)
    try:
        arr = (INPUT_RECORD * len(records))(*records)
        n = W.DWORD()
        if not k32.WriteConsoleInputW(h, arr, len(records), ctypes.byref(n)) or n.value != len(records):
            _fail("writing to the console input failed")
    finally:
        k32.CloseHandle(h)


def type_text(pid, text):
    attach(pid)
    recs = []
    for ch in text.replace("\r\n", "\n").replace("\n", "\r"):
        if ch == "\r":
            vk, state = 0x0D, 0
        else:
            scan = u32.VkKeyScanW(ch)
            vk = scan & 0xFF if scan != -1 else 0
            state = SHIFT_PRESSED if scan != -1 and scan & 0x100 else 0
        recs += [_record(vk, ch, state, True), _record(vk, ch, state, False)]
    if recs:
        _write(recs)


def press(pid, names):
    attach(pid)
    for i, name in enumerate(names):
        if name not in KEYS:
            raise ValueError(f"unknown key {name!r}")
        vk, ch, state = KEYS[name]
        _write([_record(vk, ch, state, True), _record(vk, ch, state, False)])
        if i < len(names) - 1:
            time.sleep(0.06)


def read(pid, lines=0):
    attach(pid)
    h = _open("CONOUT$", False)
    try:
        info = CSBI()
        if not k32.GetConsoleScreenBufferInfo(h, ctypes.byref(info)):
            _fail("can't read the screen buffer")
        # the visible window, down to the cursor row at least (a fresh console has blank rows below)
        top, width = info.srWindow.Top, info.dwSize.X
        bottom = max(info.srWindow.Bottom, info.dwCursorPosition.Y)
        out, buf, n = [], ctypes.create_unicode_buffer(width), W.DWORD()
        for y in range(top, bottom + 1):
            k32.ReadConsoleOutputCharacterW(h, buf, width, COORD(0, y), ctypes.byref(n))
            out.append(buf.value[:n.value].rstrip())
        while out and not out[-1]:
            out.pop()  # blank rows at the bottom aren't content
        return "\n".join(out[-int(lines):] if lines else out)
    finally:
        k32.CloseHandle(h)


def title(pid):
    attach(pid)
    buf = ctypes.create_unicode_buffer(1024)
    k32.GetConsoleTitleW(buf, 1024)
    return buf.value


def ctrl_c(pid):
    attach(pid)
    k32.SetConsoleCtrlHandler(None, True)  # don't stop ourselves
    if not k32.GenerateConsoleCtrlEvent(0, 0):  # CTRL_C_EVENT to every process on that console
        _fail("sending Ctrl-C failed")
    time.sleep(0.2)


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, pid, rest = argv[0], argv[1], argv[2:]
    try:
        if cmd == "type":
            type_text(pid, sys.stdin.buffer.read().decode("utf-8") if rest == ["-"] else " ".join(rest))
        elif cmd == "keys":
            press(pid, rest)
        elif cmd == "read":
            sys.stdout.buffer.write(read(pid, rest[0] if rest else 0).encode("utf-8"))
        elif cmd == "title":
            for p in [pid] + rest:  # a pid whose console can't be attached to (no console) is left out
                try:
                    t = title(p)
                except OSError:
                    continue
                sys.stdout.buffer.write(f"{p}\t{t}\n".encode("utf-8"))
        elif cmd == "ctrlc":
            ctrl_c(pid)
        else:
            raise ValueError(f"unknown command {cmd!r}")
    except Exception as e:  # noqa: BLE001  (reported to the caller)
        print(str(e), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
