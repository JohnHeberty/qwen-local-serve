#!/usr/bin/env python3
"""Report how much of a file is resident in the Linux page cache (via mincore)."""
import ctypes
import os
import sys

libc = ctypes.CDLL(None, use_errno=True)
libc.mmap.restype = ctypes.c_void_p
libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_long]
libc.mincore.restype = ctypes.c_int
libc.mincore.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_ubyte)]
libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]

path = sys.argv[1] if len(sys.argv) > 1 else "/root/qwen-assets/models/Qwen4-35B-A3B-HyperQwen/ple-ngram.safetensors"
fd = os.open(path, os.O_RDONLY)
try:
    size = os.fstat(fd).st_size
    ps = os.sysconf("SC_PAGE_SIZE")
    length = (size + ps - 1) // ps * ps
    addr = libc.mmap(None, length, 1, 2, fd, 0)  # PROT_READ, MAP_SHARED
    if addr in (ctypes.c_void_p(-1).value, None):
        print(f"mmap failed: errno {ctypes.get_errno()}")
        sys.exit(1)
    try:
        npages = length // ps
        vec = (ctypes.c_ubyte * npages)()
        if libc.mincore(ctypes.c_void_p(addr), length, vec) != 0:
            print(f"mincore failed: errno {ctypes.get_errno()}")
            sys.exit(1)
        resident = sum(1 for b in vec if b & 1)
        print(f"ngram cache: {resident * ps / 2**30:.2f} GiB of {size / 2**30:.2f} GiB ({100 * resident / npages:.1f}%)")
    finally:
        libc.munmap(ctypes.c_void_p(addr), length)
finally:
    os.close(fd)
