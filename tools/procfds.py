"""List the file paths a process has open, via libproc (what lsof uses)."""
import ctypes, ctypes.util, struct

_libproc = ctypes.CDLL(ctypes.util.find_library("proc") or "/usr/lib/libproc.dylib", use_errno=True)
PROC_PIDLISTFDS = 1
PROC_PIDFDVNODEPATHINFO = 2
PROX_FDTYPE_VNODE = 1
_FDINFO_SIZE = 8             # struct proc_fdinfo { int32 fd; uint32 type; }
_VNODEPATH_SIZE = 1200       # struct vnode_fdinfowithpath
_PATH_OFFSET = 24 + 152      # proc_fileinfo + vnode_info, then vip_path[1024]

def open_paths(pid):
    n = _libproc.proc_pidinfo(pid, PROC_PIDLISTFDS, 0, None, 0)
    if n <= 0:
        return set()
    buf = ctypes.create_string_buffer(n + 64 * _FDINFO_SIZE)
    n = _libproc.proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf, len(buf))
    if n <= 0:
        return set()
    out = set()
    vbuf = ctypes.create_string_buffer(_VNODEPATH_SIZE)
    for i in range(n // _FDINFO_SIZE):
        fd, typ = struct.unpack_from("iI", buf.raw, i * _FDINFO_SIZE)
        if typ != PROX_FDTYPE_VNODE:
            continue
        r = _libproc.proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, vbuf, _VNODEPATH_SIZE)
        if r == _VNODEPATH_SIZE:
            out.add(vbuf.raw[_PATH_OFFSET:].split(b"\0", 1)[0].decode("utf-8", "replace"))
    return out

PROC_PIDTBSDINFO = 3
_BSDINFO_SIZE = 136          # struct proc_bsdinfo
SSTOP = 4                    # pbi_status value for a stopped (frozen) process

def is_stopped(pid):
    """True if the process is currently stopped (SIGSTOP)."""
    buf = ctypes.create_string_buffer(_BSDINFO_SIZE)
    if _libproc.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, buf, _BSDINFO_SIZE) != _BSDINFO_SIZE:
        return False
    _flags, status = struct.unpack_from("II", buf.raw, 0)
    return status == SSTOP

def pids_for_executable(path):
    """PIDs of processes whose executable is exactly `path`."""
    n = _libproc.proc_listallpids(None, 0)
    if n <= 0:
        return []
    arr = (ctypes.c_int * (n + 64))()
    n = _libproc.proc_listallpids(arr, ctypes.sizeof(arr))
    out, pbuf = [], ctypes.create_string_buffer(4096)
    for pid in arr[:max(n, 0)]:
        if pid > 0 and _libproc.proc_pidpath(pid, pbuf, 4096) > 0 \
                and pbuf.value.decode("utf-8", "replace") == path:
            out.append(pid)
    return out

if __name__ == "__main__":
    import os, sys, tempfile, time
    with tempfile.NamedTemporaryFile(prefix="procfds_probe_") as f:
        t = time.perf_counter()
        paths = open_paths(os.getpid())
        dt = (time.perf_counter() - t) * 1000
        print("probe found:", any(p.endswith(os.path.basename(f.name)) for p in paths),
              f"({len(paths)} paths, {dt:.2f} ms)")
