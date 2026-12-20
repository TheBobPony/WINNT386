"""Assemble emu486.asm for the Windows 2000 SP4 kernels and print KERNELS entries.
usage: python -I w2k_build_emu.py <dir with ntoskrnl.exe, ntkrnlmp.exe>
Set EMU_DEFS=NO_X87 to build without the x87 emulator (the original 486-only blob)."""
import sys, os, struct, subprocess, hashlib, base64
here = os.path.dirname(os.path.abspath(__file__))
NASM = os.environ.get('NASM') or os.path.join(here, '..', 'nasm-dl', 'nasm-2.16.03', 'nasm.exe')
X87DIR = os.path.join(here, 'x87')

K = {
    'ntoskrnl.exe': dict(BUGCHECK_JNE=0x55976f, IDT6_HANDLER=0x558d1c, KITRAP06=0x466e6a,
                         MMACCESSFAULT=0x44a1ee, MMAF_LOCALS=0x20, KE386CALLBIOS=0x4e9e32,
                         KITRAP07_JNE=0x467406, NPX_ORIG=0x467630, NPX_RAISE=0x467526, NPX_AV=0x46765d,
                         DISPATCH0=0x4664af, TRAP_EXIT=0x465f46,
                         THRINIT_ORIG=0x432d9f, THRINIT_RET=0x432cb1),
    'ntkrnlmp.exe': dict(BUGCHECK_JNE=0x55240a, IDT6_HANDLER=0x551954, KITRAP06=0x467b68,
                         MMACCESSFAULT=0x44a1c0, MMAF_LOCALS=0x24, KE386CALLBIOS=0x4c558a,
                         KITRAP07_JNE=0x468115, NPX_ORIG=0x468317, NPX_RAISE=0x46820c, NPX_AV=0x468346,
                         DISPATCH0=0x4671a9, TRAP_EXIT=0x466c38,
                         THRINIT_ORIG=0x432f9d, THRINIT_RET=0x432fab),
}

def up(x, a):
    return (x + a - 1) // a * a

defs = os.environ.get('EMU_DEFS', '').split()
x87 = 'NO_X87' not in defs
defs = [x for x in defs if x != 'NO_X87']
for name, k in K.items():
    path = os.path.join(sys.argv[1], name)
    d = open(path, 'rb').read()
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    opt = pe + 24
    base = struct.unpack_from('<I', d, opt + 28)[0]
    nsec = struct.unpack_from('<H', d, pe + 6)[0]
    optsz = struct.unpack_from('<H', d, pe + 20)[0]
    lvsz, lva, lrsz, lraw = struct.unpack_from('<IIII', d, opt + optsz + 40 * (nsec - 1) + 8)
    origin = base + up(lva + max(lvsz, lrsz), 0x1000)
    out = os.path.join(here, f'w2k_emu_{name}.bin')
    args = [NASM, '-f', 'bin', '-DW2K', f'-DORIGIN={origin:#x}', f"-DMMAF_LOCALS={k['MMAF_LOCALS']:#x}"]
    args += [f'-D{x}={k[x]:#x}' for x in ('KITRAP06', 'MMACCESSFAULT', 'KE386CALLBIOS')]
    if x87:
        args += ['-DX87', '-I', X87DIR + os.sep]
        args += [f'-D{x}={k[x]:#x}' for x in ('NPX_ORIG', 'NPX_RAISE', 'NPX_AV', 'DISPATCH0', 'TRAP_EXIT', 'THRINIT_RET')]
    args += [f'-D{x}' for x in defs]                                       # debug builds
    args += [os.path.join(here, 'emu486.asm'), '-o', out]
    subprocess.run(args, check=True)
    emu = open(out, 'rb').read()
    print(f"    '{name}': dict(")
    secs = [struct.unpack_from('<IIII', d, opt + optsz + 40 * i + 8) for i in range(nsec)]
    foff = lambda a: next(raw + a - base - va for vsz, va, rsz, raw in secs if va <= a - base < va + rsz)
    sig = ', '.join(f"{a:#x}: '{d[foff(a):foff(a) + 16].hex()}'" for a in sorted({v for v in k.values() if v >= base}))
    print(f"        origin={origin:#x},")
    print(f"        sig={{{sig}}},")
    print('        ' + ', '.join(f'{x}={k[x]:#x}' for x in k) + ',')
    print(f"        emu_sha1='{hashlib.sha1(emu).hexdigest()}', emu_b64='{base64.b64encode(emu).decode()}'),")
    print(f'# {name}: origin {origin:#x}, {len(emu)} bytes', file=sys.stderr)
