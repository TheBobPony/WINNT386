"""Diagnostic: make a patched XP kernel's KeBugCheckEx save its return address, code
and first two parameters to CMOS 0x70-0x7F (unused on the exp4349 board), then halt instead of rebooting.
The stub goes into spare bytes at the end of the .emu486 section.
usage: python -I bugcheck_crumb.py <patched ntkrnlmp.exe|ntoskrnl.exe> <out>"""
import sys, os, struct, subprocess, tempfile, hashlib
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
here = os.path.dirname(os.path.abspath(__file__))
NASM = os.environ.get('NASM') or 'nasm'

KBE = {'8471fa20713e41193b9476d6165779b23ff03458': 0x45c7f3,   # ntoskrnl.exe (patched, CPUID)
       '597b773ac8be8f0d17377e1206e5f4e063ef4b94': 0x460657,   # ntkrnlmp.exe (patched, CPUID)
       '5affdd6a69b3b6c60f1326e06c9d76f41f214e78': 0x460657,   # ntkrnlmp.exe (patched, MmAccessFault fix)
       'd642447e68a966aec618b6178ba11344550a637a': 0x45c7f3,   # ntoskrnl.exe (patched, MmAccessFault fix)
       '56f2bdf15d73fcea456c08331d545fb50d0a4cd8': 0x460657,   # ntkrnlmp.exe (patched, CX8 fix)
       '6d2d20bb356c217400d0a28b58a5d14f12fb740e': 0x45c7f3,   # ntoskrnl.exe (patched, CX8 fix)
       'e09142b54e3264b7ecd18475985a58800de2d050': 0x460657,   # ntkrnlmp.exe (patched)
       '787274f7201e2ee73432b8128b7f3b7ca22242aa': 0x45c7f3}   # ntoskrnl.exe (patched)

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

src, dst = sys.argv[1], sys.argv[2]
d = bytearray(open(src, 'rb').read())
kbe = int(sys.argv[sys.argv.index('--kbe') + 1], 16) if '--kbe' in sys.argv else KBE[hashlib.sha1(d).hexdigest()]
pe = struct.unpack_from('<I', d, 0x3c)[0]
opt = pe + 24
base = struct.unpack_from('<I', d, opt + 28)[0]
nsec = struct.unpack_from('<H', d, pe + 6)[0]
optsz = struct.unpack_from('<H', d, pe + 20)[0]
secs = [struct.unpack_from('<IIII', d, opt + optsz + 40 * i + 8) for i in range(nsec)]
vsz, va, rsz, raw = secs[-1]
assert d[opt + optsz + 40 * (nsec - 1):][:7] == b'.emu486'

def foff(a):
    for vs, v, rs, r in secs:
        if v <= a - base < v + rs:
            return r + a - base - v
    raise ValueError(hex(a))

frames = '--frames' in sys.argv     # save the caller's frame chain instead of the arguments
sec = bytes(d[raw:raw + rsz])
stub_off = (len(sec.rstrip(b'\0')) + 0xf) & ~0xf     # first free, 16-aligned spot after the emulator
stub = base + va + stub_off
# --frames: [ebp+4] (who called the function that bugchecks), the bugcheck code,
#           the return address into that function, and the next frame's return address
grab = """
        mov     esi, ebp
        mov     ecx, [esi]
        push    dword [ecx+4]
        push    dword [esp+4]
        push    dword [esp+12]
        push    dword [esi+4]
""" if frames else ''
if '--callbytes' in sys.argv:  # [ebp+4], ebp, then the 8 code bytes before [ebp+4]
    grab = """
        mov     ebx, [ebp+4]
        push    dword [ebx-4]
        push    dword [ebx-8]
        push    ebp
        push    ebx
"""
if '--module' in sys.argv:    # [ebp+4], then base, TimeDateStamp, SizeOfImage of the module it is in
    grab = """
        mov     ebx, [ebp+4]
        and     ebx, 0xFFFFF000
        mov     ecx, 512
.s:     mov     edx, ebx
        shr     edx, 22
        test    byte [0xC0300000+edx*4], 1
        jz      .skip
        mov     edx, ebx
        shr     edx, 12
        test    byte [0xC0000000+edx*4], 1
        jz      .skip
        cmp     word [ebx], 0x5A4D
        je      .found
.skip:  sub     ebx, 0x1000
        loop    .s
        push    0
        push    0
        push    0
        jmp     .out
.found: mov     edx, [ebx+0x3C]
        push    dword [ebx+edx+0x50]
        push    dword [ebx+edx+8]
        push    ebx
.out:   push    dword [ebp+4]
"""
asm = f"""
BITS 32
ORG {stub:#x}
        cli
{grab}
        mov     esi, esp
        mov     ecx, 0x70
.l:     mov     al, cl
        out     0x70, al
        mov     al, [esi]
        out     0x71, al
        inc     esi
        inc     ecx
        cmp     ecx, 0x80
        jb      .l
.h:     hlt
        jmp     .h
"""
with tempfile.TemporaryDirectory() as t:
    open(os.path.join(t, 's.asm'), 'w').write(asm)
    subprocess.run([NASM, '-f', 'bin', os.path.join(t, 's.asm'), '-o', os.path.join(t, 's.bin')], check=True)
    code = open(os.path.join(t, 's.bin'), 'rb').read()
assert stub_off + len(code) <= rsz, f'no room: {len(code)} bytes at {stub_off:#x}, section {rsz:#x}'
d[raw + stub_off:raw + stub_off + len(code)] = code
o = foff(kbe)
assert d[o:o + 5] == b'\x8b\xff\x55\x8b\xec', d[o:o + 5].hex()
d[o:o + 5] = b'\xe9' + struct.pack('<i', stub - (kbe + 5))
struct.pack_into('<I', d, opt + 64, 0)
struct.pack_into('<I', d, opt + 64, pe_checksum(bytes(d), opt + 64))
open(dst, 'wb').write(d)
print(dst, hashlib.sha1(d).hexdigest())
