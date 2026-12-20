#!/usr/bin/env python3
"""
nt4_386_patch.py - make Windows NT 4.0 (SP6 slipstreamed, NT4ALIVE build) install and run on a 386.

usage:
    python nt4_386_patch.py iso    <input.iso>  <output.iso>    patch a copy of the CD image
    python nt4_386_patch.py kernel <NTOSKRNL.EXE|NTKRNLMP.EXE> <output.exe>  patch just a kernel

What it changes (every file keeps its size, so the ISO is patched in place):

  I386\\WINNT.EXE      DOS Setup: its CPU probe returns 3 on a 386; make it return 4.
  I386\\SETUPLDR.BIN   Setup loader: skip "Windows NT requires an 80486 or later processor".
  I386\\NTOSKRNL.EXE   Kernel (uniprocessor; what the installed system runs) and
  I386\\NTKRNLMP.EXE   multiprocessor kernel (what text-mode Setup runs), each:
        - skip KeBugCheckEx(UNSUPPORTED_PROCESSOR, 0x386) in KiInitializeKernel
        - the never-used .reloc section becomes '.emu486', a resident code section holding an
          invalid-opcode (#UD) handler that emulates the 486 instructions NT uses:
          CMPXCHG, XADD, BSWAP, CMPXCHG8B, INVLPG, INVD/WBINVD. Anything else goes on to
          the original KiTrap06. Memory operands are faulted in (copy-on-write broken) via
          MmAccessFault before the read-modify-write, which then runs with interrupts off.
        - IDT vector 6 points at the handler.
        - A 386 has no CR0.WP bit, so kernel-mode writes ignore read-only user pages and
          land in shared copy-on-write pages (DLL data, the low-memory view used for video
          BIOS calls) instead of making private copies. Two hooks restore 486 behaviour:
            MmAccessFault: when a fault maps a user page copy-on-write, immediately take a
              write fault on it as well, so the process gets its private copy up front.
            Ke386CallBios: before it writes its INT stub, VDM TIB and V86 stack into
              0x10000-0x13FFF, write-fault every page there that is not yet writable.
        - PE checksum is recomputed.

Files are not checked by hash, so other languages of the same build work: each patch spot
must hold the expected code (the kernels at every address the patch and the emulator use;
WINNT.EXE and SETUPLDR.BIN by a pattern that must occur once).
The handler's source is emu486.asm (NASM); its two assembled builds are embedded below.
"""
import base64, hashlib, shutil, struct, sys

# ----------------------------------------------------------------------------- kernel
KBASE = 0x80100000
# The same patch for both kernels. Text-mode Setup runs the multiprocessor kernel; the
# installed system runs the uniprocessor one. Each has its own build of the emulator,
# assembled from emu486.asm at that kernel's addresses (see EMU_NASM_DEFINES).
KERNELS = {
    'NTOSKRNL.EXE': dict(
        sig={0x8012cb0a: '558bec83ec30c745f000000000535657', 0x801406fc: 'f7442408000002000f84a503000060b8', 0x801759de: '64a100000000558bec6aff68285a1480', 0x801cc6a0: 'fc061480008e08002c0c1480008e0800', 0x801cd771: '750f51515168860300006a5de86c8ef4'},   # 4.0.1381 SP6, 937984 bytes
        BUGCHECK_JNE=0x801cd771,   # 75 0F -> EB 0F
        IDT6_HANDLER=0x801cc6a0,   # IDT template entry 6 (dd KiTrap06)
        KITRAP06=0x801406fc,
        MMACCESSFAULT=0x8012cb0a,  # 55 8B EC 83 EC 30 -> jmp EMU_ORIGIN+10
        KE386CALLBIOS=0x801759de,  # 64 A1 00 00 00 00 -> jmp EMU_ORIGIN+5
        EMU_ORIGIN=0x801dbe40,     # start of .reloc, where the handler is assembled to run
        emu_sha1='7be2c09ecc6c600dbde183d9747bdce1e9119caf',
        emu_b64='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'),
    'NTKRNLMP.EXE': dict(
        sig={0x8012f42a: '558bec83ec30c745f000000000535657', 0x801437f0: 'f7442408000002000f84b603000060b8', 0x8017979a: '64a100000000558bec6aff68388e1480', 0x801d068c: 'f0371480008e0800343d1480008e0800', 0x801d1ae6: '750f51515168860300006a5de8415bf4'},   # 4.0.1381 SP6 MP, 958336 bytes
        BUGCHECK_JNE=0x801d1ae6,
        IDT6_HANDLER=0x801d068c,
        KITRAP06=0x801437f0,
        MMACCESSFAULT=0x8012f42a,
        KE386CALLBIOS=0x8017979a,
        EMU_ORIGIN=0x801e0300,
        emu_sha1='2eb63cb9a97ede69462544f3949b23ea21fe9d5d',
        emu_b64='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'),
}
# nasm -f bin -DORIGIN=<EMU_ORIGIN> -DKITRAP06=.. -DMMACCESSFAULT=.. -DKE386CALLBIOS=.. emu486.asm
EMU_NASM_DEFINES = ('EMU_ORIGIN', 'KITRAP06', 'MMACCESSFAULT', 'KE386CALLBIOS')

def pe_checksum(d, csum_off):
    s = 0
    buf = d + (b'\0' if len(d) % 2 else b'')
    for i in range(0, len(buf), 2):
        if csum_off <= i < csum_off + 4:
            continue
        s += buf[i] | (buf[i + 1] << 8)
        s = (s & 0xFFFF) + (s >> 16)
    s = (s & 0xFFFF) + (s >> 16)
    return (s + len(d)) & 0xFFFFFFFF

def patch_kernel(data):
    d = bytearray(data)
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    nsec = struct.unpack_from('<H', d, pe + 6)[0]
    optsz = struct.unpack_from('<H', d, pe + 20)[0]
    opt = pe + 24
    secs = []
    for i in range(nsec):
        o = opt + optsz + 40 * i
        vsz, va, rsz, raw = struct.unpack_from('<IIII', d, o + 8)
        secs.append((o, d[o:o + 8].rstrip(b'\0'), va, rsz, raw))

    def foff(addr):
        rva = addr - KBASE
        for o, name, va, rsz, raw in secs:
            if va <= rva < va + rsz:
                return raw + rva - va
        raise ValueError(hex(addr))

    # Which kernel is this? Not a whole-file hash: kernels of other languages differ only in
    # their resources (translated version strings). Every address the patch and the
    # emulator use must hold the code they were built against.
    def holds(addr, expect):
        try:
            o = foff(addr)
        except ValueError:
            return False
        return d[o:o + len(expect)] == expect
    match = [k for k in KERNELS.values()
             if all(holds(a, bytes.fromhex(h)) for a, h in k['sig'].items())]
    assert match, 'not a Windows NT 4.0 SP6 NTOSKRNL.EXE / NTKRNLMP.EXE (code differs at the patched addresses)'
    k = match[0]
    emu = base64.b64decode(k['emu_b64'])
    assert hashlib.sha1(emu).hexdigest() == k['emu_sha1']
    BUGCHECK_JNE, IDT6_HANDLER, KITRAP06 = k['BUGCHECK_JNE'], k['IDT6_HANDLER'], k['KITRAP06']
    MMACCESSFAULT, KE386CALLBIOS, EMU_ORIGIN = k['MMACCESSFAULT'], k['KE386CALLBIOS'], k['EMU_ORIGIN']

    o = foff(BUGCHECK_JNE)
    assert d[o:o + 2] == b'\x75\x0f'
    d[o] = 0xEB

    hdr, name, va, rsz, raw = [s for s in secs if s[1] == b'.reloc'][0]
    assert KBASE + va == EMU_ORIGIN and len(emu) <= rsz
    d[hdr:hdr + 8] = b'.emu486\0'
    struct.pack_into('<I', d, hdr + 8, rsz)            # VirtualSize
    struct.pack_into('<I', d, hdr + 36, 0x60000020)    # code | execute | read, not discardable
    d[raw:raw + rsz] = emu + bytes(rsz - len(emu))
    struct.pack_into('<II', d, opt + 96 + 8 * 5, 0, 0) # no base relocations (kernel loads at its base)
    ch = struct.unpack_from('<H', d, pe + 22)[0]
    struct.pack_into('<H', d, pe + 22, ch | 1)         # IMAGE_FILE_RELOCS_STRIPPED

    o = foff(IDT6_HANDLER)
    assert struct.unpack_from('<I', d, o)[0] == KITRAP06
    struct.pack_into('<I', d, o, EMU_ORIGIN)

    for fn, prologue, entry in ((KE386CALLBIOS, b'\x64\xa1\x00\x00\x00\x00', EMU_ORIGIN + 5),
                                (MMACCESSFAULT, b'\x55\x8b\xec\x83\xec\x30', EMU_ORIGIN + 10)):
        o = foff(fn)
        assert d[o:o + 6] == prologue, hex(fn)
        d[o:o + 6] = b'\xe9' + struct.pack('<i', entry - (fn + 5)) + b'\x90'

    csum = opt + 64
    struct.pack_into('<I', d, csum, 0)
    struct.pack_into('<I', d, csum, pe_checksum(bytes(d), csum))
    return bytes(d)

# ----------------------------------------------------------------------------- setup files
def find_once(d, pattern, what):
    """Offset of the one place a code pattern occurs. Setup files of other languages have
    the same code at other offsets (their messages are translated), so search, not hash."""
    at = d.find(pattern)
    assert at >= 0 and d.find(pattern, at + 1) < 0, f'{what}: expected code found {d.count(pattern)} times, not once'
    return at

def patch_winnt(data):
    d = bytearray(data)
    # CPU probe tail: mov ax,0 / jmp +3 / mov ax,3 / popf / ret  ->  mov ax,4
    o = find_once(d, b'\xb8\x00\x00\xeb\x03\xb8\x03\x00\x9d\xc3', 'WINNT.EXE')
    d[o + 6] = 0x04
    return bytes(d)

def patch_setupldr(data):
    d = bytearray(data)
    # call Is386 / test al,al / je ok / push 236Dh (requires 80486) ->  jmp ok
    d[find_once(d, b'\x84\xc0\x74\x0d\x68\x6d\x23\x00\x00', 'SETUPLDR.BIN 80486 check') + 2] = 0xEB
    return bytes(d)

ISO_PATCHES = {
    ('I386', 'WINNT.EXE'): patch_winnt,
    ('I386', 'SETUPLDR.BIN'): patch_setupldr,
    ('I386', 'NTOSKRNL.EXE'): patch_kernel,
    ('I386', 'NTKRNLMP.EXE'): patch_kernel,
}

# ----------------------------------------------------------------------------- ISO 9660
def iso_files(f):
    """Yield (path tuple, extent lba, size) for every file in every volume descriptor tree."""
    seen = set()
    lba = 16
    while True:
        f.seek(lba * 2048)
        vd = f.read(2048)
        if vd[1:6] != b'CD001' or vd[0] == 255:
            break
        if vd[0] in (1, 2):
            joliet = vd[0] == 2
            root = vd[156:190]
            stack = [((), struct.unpack_from('<I', root, 2)[0], struct.unpack_from('<I', root, 10)[0])]
            while stack:
                path, ext, size = stack.pop()
                if ext in seen:
                    continue
                seen.add(ext)
                f.seek(ext * 2048)
                buf = f.read(size)
                p = 0
                while p < len(buf):
                    ln = buf[p]
                    if ln == 0:
                        p = (p // 2048 + 1) * 2048
                        continue
                    e_ext, e_size = struct.unpack_from('<I', buf, p + 2)[0], struct.unpack_from('<I', buf, p + 10)[0]
                    flags, nl = buf[p + 25], buf[p + 32]
                    raw = buf[p + 33:p + 33 + nl]
                    p += ln
                    if raw in (b'\0', b'\1'):
                        continue
                    name = raw.decode('utf-16-be' if joliet else 'latin1').split(';')[0].upper()
                    if flags & 2:
                        stack.append((path + (name,), e_ext, e_size))
                    else:
                        yield path + (name,), e_ext, e_size
        lba += 1

def patch_iso(src, dst):
    print(f'copying {src} -> {dst}')
    shutil.copyfile(src, dst)
    done = {}
    with open(dst, 'r+b') as f:
        targets = {}
        for path, ext, size in iso_files(f):
            key = path[-2:] if len(path) >= 2 else path
            if key in ISO_PATCHES:
                targets.setdefault(ext, (key, size))
        for ext, (key, size) in targets.items():
            f.seek(ext * 2048)
            old = f.read(size)
            new = ISO_PATCHES[key](old)
            assert len(new) == size
            f.seek(ext * 2048)
            f.write(new)
            done[key] = (hashlib.sha1(old).hexdigest(), hashlib.sha1(new).hexdigest())
            print(f'  patched {"\\".join(key):20} at LBA {ext}  {done[key][0][:12]} -> {done[key][1][:12]}')
    missing = set(ISO_PATCHES) - set(done)
    if missing:
        raise SystemExit(f'not found in ISO: {missing}')
    print('done')

if __name__ == '__main__':
    if len(sys.argv) != 4 or sys.argv[1] not in ('iso', 'kernel'):
        raise SystemExit(__doc__)
    if sys.argv[1] == 'iso':
        patch_iso(sys.argv[2], sys.argv[3])
    else:
        out = patch_kernel(open(sys.argv[2], 'rb').read())
        open(sys.argv[3], 'wb').write(out)
        print('kernel patched, sha1', hashlib.sha1(out).hexdigest())
