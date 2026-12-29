"""What the tests need from the system and what is different on Windows."""

import contextlib
import os
import re
import signal
import stat
import sys
import time
import unittest

WINDOWS = sys.platform == "win32"

if WINDOWS:
    import ctypes
    import enum
    import msvcrt
    import subprocess

    # The numbers of libwired, see wi-windows.h. Python has only those of the C library.
    class Signals(enum.IntEnum):
        SIGHUP = 1
        SIGKILL = 9
        SIGPIPE = 13
        SIGUSR1 = 30
        SIGUSR2 = 31

    for number in Signals:
        setattr(signal, number.name, number)

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.OpenEventW.restype = ctypes.c_void_p
    kernel32.OpenEventW.argtypes = (ctypes.c_uint32, ctypes.c_int, ctypes.c_wchar_p)
    kernel32.SetEvent.argtypes = (ctypes.c_void_p,)
    kernel32.CloseHandle.argtypes = (ctypes.c_void_p,)
    kernel32.LocalFree.argtypes = (ctypes.c_void_p,)
    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)
    EVENT_MODIFY_STATE = 2
    SE_FILE_OBJECT = 1
    DACL_SECURITY_INFORMATION = 4
    EVERYONE = "*S-1-1-0"
    # What libwired puts in the place of characters that names can not contain here.
    STAND_INS = {ord(character): 0xF000 + ord(character) for character in [*map(chr, range(1, 32)), *'<>:"|?*']}

    class TokenPrivileges(ctypes.Structure):
        _pack_ = 4
        _fields_ = (("count", ctypes.c_uint32), ("luid", ctypes.c_int64), ("attributes", ctypes.c_uint32))

    def drop_privileges():
        """A shell of MSYS2 passes on privileges of administrators that make all files accessible."""
        kernel32.GetCurrentProcess.restype = ctypes.c_void_p
        token = ctypes.c_void_p()
        if not advapi32.OpenProcessToken(ctypes.c_void_p(kernel32.GetCurrentProcess()), 0x20 | 0x8, ctypes.byref(token)):
            raise ctypes.WinError(ctypes.get_last_error())
        for name in ("SeBackupPrivilege", "SeRestorePrivilege"):
            privileges = TokenPrivileges(1, 0, 0)
            luid = ctypes.c_int64()
            advapi32.LookupPrivilegeValueW(None, ctypes.c_wchar_p(name), ctypes.byref(luid))
            privileges.luid = luid.value
            advapi32.AdjustTokenPrivileges(token, False, ctypes.byref(privileges), 0, None, None)
        kernel32.CloseHandle(token)

    drop_privileges()

    def user_id():
        return 1

    group_id = user_id

    USER_SID = re.search(r"S-1-5-[\d-]+", subprocess.run(["whoami", "/user", "/fo", "csv", "/nh"], check=True,
                                                         capture_output=True, text=True, errors="replace").stdout)[0]

    def stored_name(name):
        return name if os.path.isabs(name) else name.translate(STAND_INS)

    def lock(file):
        """Lock a file without waiting, or raise an OSError."""
        msvcrt.locking(file.fileno(), msvcrt.LK_NBLCK, 1)

    @contextlib.contextmanager
    def locked_folder(folder):
        """What Wired Classic Server.app does while it changes the files."""
        with open(os.path.join(folder, ".lock"), "ab") as file:
            file.seek(0)
            patiently(lock, file)
            yield

    def patiently(function, *arguments):
        """Files can not be opened or replaced while another program does certain things with them."""
        deadline = time.monotonic() + 5
        while True:
            try:
                return function(*arguments)
            except PermissionError:
                if time.monotonic() > deadline:
                    raise
                time.sleep(0.005)

    def symlink(target, path):
        """Windows does not follow a relative link with other separators."""
        os.symlink(target.replace("/", "\\"), path)

    def move_database(source, target):
        """The library for it opens the file so that nobody can move it before the server has ended."""
        try:
            os.rename(source, target)
        except PermissionError:
            raise unittest.SkipTest("the database can not be moved away from a running server on Windows") from None

    def send_signal(process, number):
        if number == signal.SIGKILL:
            return process.kill()
        event = kernel32.OpenEventW(EVENT_MODIFY_STATE, False, "Global\\libwired-%d-%d" % (process.pid, number))
        if not event:
            if process.poll() is None:
                raise ctypes.WinError(ctypes.get_last_error())
            return
        kernel32.SetEvent(event)
        kernel32.CloseHandle(event)

    def chmod(path, mode):
        """Only whether the owner can read and write, and whether others have the rights they have in the folder."""
        denied = (["RD"] if not mode & stat.S_IRUSR else []) + (["WD", "AD", "DC"] if not mode & stat.S_IWUSR else [])
        commands = [["/reset"] if mode & 0o077 else ["/remove:d", EVERYONE]]
        if denied:
            commands.append(["/deny", "%s:(%s)" % (EVERYONE, ",".join(denied))])
        for options in commands:
            subprocess.run(["icacls", path, *options], check=True, capture_output=True)

    def is_private(path):
        """Whether only the user, the system and administrators have rights, none of them inherited."""
        descriptor, text = ctypes.c_void_p(), ctypes.c_wchar_p()
        error = advapi32.GetNamedSecurityInfoW(ctypes.c_wchar_p(path), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                                               None, None, None, None, ctypes.byref(descriptor))
        if error:
            raise ctypes.WinError(error)
        advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, 1, DACL_SECURITY_INFORMATION,
                                                                      ctypes.byref(text), None)
        flags, *entries = text.value.replace(")", "").split("(")
        kernel32.LocalFree(ctypes.cast(text, ctypes.c_void_p))
        kernel32.LocalFree(descriptor)
        inherited = "OICI" if os.path.isdir(path) else ""
        return "P" in flags[2:] and sorted(entries) == sorted("A;%s;FA;;;%s" % (inherited, user) for user in ("BA", "SY", USER_SID))
else:
    import fcntl

    user_id = os.getuid
    group_id = os.getgid
    chmod = os.chmod

    def stored_name(name):
        return name

    def lock(file):
        """Lock a file without waiting, or raise an OSError."""
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)

    @contextlib.contextmanager
    def locked_folder(folder):
        """What Wired Classic Server.app does while it changes the files."""
        descriptor = os.open(folder, os.O_RDONLY | os.O_CLOEXEC)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            yield
        finally:
            os.close(descriptor)

    move_database = os.rename
    symlink = os.symlink

    def patiently(function, *arguments):
        return function(*arguments)

    def send_signal(process, number):
        process.send_signal(number)

    def is_private(path):
        """Whether only the owner has rights."""
        return stat.S_IMODE(os.stat(path).st_mode) == (0o700 if os.path.isdir(path) else 0o600)
