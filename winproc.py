"""Windows process list for the agent providers (docs/TERMINAL.md). Standard library only (ctypes).

What `ps` and `lsof` give on macOS: every process with its parent, name, start time and CPU time, plus the
command line and working folder of the few processes Hailback looks at closely. Read-only: it never changes
or signals a process.
"""
import ctypes
import os
import sys

if sys.platform != "win32":  # importable everywhere, usable only on Windows
    raise ImportError("winproc is Windows-only")

from ctypes import wintypes as W

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
ntdll = ctypes.WinDLL("ntdll")
shell32 = ctypes.WinDLL("shell32")

TH32CS_SNAPPROCESS = 0x2
QUERY_LIMITED, QUERY_INFO, VM_READ = 0x1000, 0x0400, 0x0010
INVALID_HANDLE = ctypes.c_void_p(-1).value


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [("dwSize", W.DWORD), ("cntUsage", W.DWORD), ("th32ProcessID", W.DWORD),
                ("th32DefaultHeapID", ctypes.c_size_t), ("th32ModuleID", W.DWORD), ("cntThreads", W.DWORD),
                ("th32ParentProcessID", W.DWORD), ("pcPriClassBase", ctypes.c_long), ("dwFlags", W.DWORD),
                ("szExeFile", W.WCHAR * 260)]


class UNICODE_STRING(ctypes.Structure):
    _fields_ = [("Length", W.USHORT), ("MaximumLength", W.USHORT), ("Buffer", ctypes.c_void_p)]


class PROCESS_BASIC_INFORMATION(ctypes.Structure):
    _fields_ = [("ExitStatus", ctypes.c_long), ("PebBaseAddress", ctypes.c_void_p), ("AffinityMask", ctypes.c_size_t),
                ("BasePriority", ctypes.c_long), ("UniqueProcessId", ctypes.c_size_t),
                ("InheritedFromUniqueProcessId", ctypes.c_size_t)]


k32.CreateToolhelp32Snapshot.restype = W.HANDLE
k32.CreateToolhelp32Snapshot.argtypes = [W.DWORD, W.DWORD]
k32.Process32FirstW.argtypes = k32.Process32NextW.argtypes = [W.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
k32.OpenProcess.restype = W.HANDLE
k32.OpenProcess.argtypes = [W.DWORD, W.BOOL, W.DWORD]
k32.CloseHandle.argtypes = [W.HANDLE]
k32.GetProcessTimes.argtypes = [W.HANDLE] + [ctypes.POINTER(W.FILETIME)] * 4
k32.ReadProcessMemory.argtypes = [W.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                                  ctypes.POINTER(ctypes.c_size_t)]
ntdll.NtQueryInformationProcess.restype = ctypes.c_long
ntdll.NtQueryInformationProcess.argtypes = [W.HANDLE, ctypes.c_int, ctypes.c_void_p, W.ULONG, ctypes.POINTER(W.ULONG)]
shell32.CommandLineToArgvW.restype = ctypes.POINTER(W.LPWSTR)
shell32.CommandLineToArgvW.argtypes = [W.LPCWSTR, ctypes.POINTER(ctypes.c_int)]
k32.LocalFree.argtypes = [ctypes.c_void_p]
k32.QueryFullProcessImageNameW.argtypes = [W.HANDLE, W.DWORD, W.LPWSTR, ctypes.POINTER(W.DWORD)]

EPOCH_DIFF = 11644473600  # seconds between 1601-01-01 (FILETIME) and 1970-01-01


def processes():
    """[(pid, parent pid, exe name)] for every process."""
    snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    if not snap or snap == INVALID_HANDLE:
        return []
    out = []
    try:
        e = PROCESSENTRY32W()
        e.dwSize = ctypes.sizeof(e)
        ok = k32.Process32FirstW(snap, ctypes.byref(e))
        while ok:
            out.append((int(e.th32ProcessID), int(e.th32ParentProcessID), e.szExeFile))
            ok = k32.Process32NextW(snap, ctypes.byref(e))
    finally:
        k32.CloseHandle(snap)
    return out


def _open(pid, access):
    h = k32.OpenProcess(access, False, int(pid))
    return h or None


def times(pid):
    """(start time as a Unix timestamp, CPU seconds used so far), or (0, 0) if it can't be read."""
    h = _open(pid, QUERY_LIMITED)
    if not h:
        return 0.0, 0.0
    try:
        c, x, k, u = W.FILETIME(), W.FILETIME(), W.FILETIME(), W.FILETIME()
        if not k32.GetProcessTimes(h, ctypes.byref(c), ctypes.byref(x), ctypes.byref(k), ctypes.byref(u)):
            return 0.0, 0.0
        ft = lambda f: (f.dwHighDateTime << 32) | f.dwLowDateTime
        return ft(c) / 1e7 - EPOCH_DIFF, (ft(k) + ft(u)) / 1e7
    finally:
        k32.CloseHandle(h)


def cmdline(pid):
    """The process's command line ("" if it can't be read). Windows 8.1 and later."""
    h = _open(pid, QUERY_LIMITED)
    if not h:
        return ""
    try:
        buf = ctypes.create_string_buffer(65536)
        n = W.ULONG()
        if ntdll.NtQueryInformationProcess(h, 60, buf, len(buf), ctypes.byref(n)) != 0:  # ProcessCommandLineInformation
            return ""
        us = UNICODE_STRING.from_buffer(buf)
        return ctypes.wstring_at(us.Buffer, us.Length // 2) if us.Buffer else ""
    finally:
        k32.CloseHandle(h)


def exe_path(pid):
    """Full path of the process's program file ("" if it can't be read)."""
    h = _open(pid, QUERY_LIMITED)
    if not h:
        return ""
    try:
        buf, n = ctypes.create_unicode_buffer(1024), W.DWORD(1024)
        return buf.value if k32.QueryFullProcessImageNameW(h, 0, buf, ctypes.byref(n)) else ""
    finally:
        k32.CloseHandle(h)


def argv(line):
    """Split a command line the way Windows programs do."""
    if not line:
        return []
    n = ctypes.c_int()
    p = shell32.CommandLineToArgvW(line, ctypes.byref(n))
    if not p:
        return line.split()
    try:
        return [p[i] for i in range(n.value)]
    finally:
        k32.LocalFree(p)


def _read(h, addr, size):
    buf = ctypes.create_string_buffer(size)
    n = ctypes.c_size_t()
    if not k32.ReadProcessMemory(h, ctypes.c_void_p(addr), buf, size, ctypes.byref(n)) or n.value != size:
        raise OSError("read failed")
    return buf.raw


def cwd(pid):
    """The process's working folder ("" if it can't be read): read from its process parameters, as psutil does.
    64-bit processes only (a 32-bit one gives "")."""
    if ctypes.sizeof(ctypes.c_void_p) != 8:
        return ""
    h = _open(pid, QUERY_INFO | VM_READ)
    if not h:
        return ""
    try:
        wow = ctypes.c_size_t()
        if ntdll.NtQueryInformationProcess(h, 26, ctypes.byref(wow), ctypes.sizeof(wow), None) == 0 and wow.value:
            return ""  # 32-bit process: its folder lives in the 32-bit structures
        pbi = PROCESS_BASIC_INFORMATION()
        if ntdll.NtQueryInformationProcess(h, 0, ctypes.byref(pbi), ctypes.sizeof(pbi), None) != 0 or not pbi.PebBaseAddress:
            return ""
        params = int.from_bytes(_read(h, pbi.PebBaseAddress + 0x20, 8), "little")
        cur = _read(h, params + 0x38, 16)  # RTL_USER_PROCESS_PARAMETERS.CurrentDirectory.DosPath
        length, addr = int.from_bytes(cur[0:2], "little"), int.from_bytes(cur[8:16], "little")
        if not length or not addr:
            return ""
        path = _read(h, addr, length).decode("utf-16-le", "replace")
        return path.rstrip("\\") if len(path) > 3 else path  # C:\Users\you\ -> C:\Users\you, but keep C:\
    except OSError:
        return ""
    finally:
        k32.CloseHandle(h)


if __name__ == "__main__":  # quick look: python winproc.py
    me = os.getpid()
    print(me, times(me), cmdline(me), cwd(me), sep="\n")
