"""Assemble emu486.asm for the Windows "Longhorn" build 5001 kernels and print KERNELS entries.
usage: python -I lh5001_build_emu.py <dir with ntoskrnl.exe, ntkrnlmp.exe>
Builds with -DXP -DSRV03 -DMPDIRTY: build 5001 comes from the Server 2003 code base and has its
KTHREAD layout; MPDIRTY works around its MmAccessFault taking a 386 write fault for a spurious
one on multiprocessor kernels (see emu486.asm)."""
import sys, os, struct, subprocess, hashlib, base64
here = os.path.dirname(os.path.abspath(__file__))
NASM = os.environ.get('NASM') or 'nasm'
X87DIR = os.path.join(here, 'x87')

K = {
    'ntoskrnl.exe': dict(BUGCHECK_JNE=0x5f321c, IDT6_HANDLER=0x5f18c8, KITRAP06=0x47b584,
                         MMACCESSFAULT=0x4510d4, KE386CALLBIOS=0x50a248, SEH_PROLOG=0x474860,
                         CX8_JS=0x5f33cc, CX8_BACK=0x5f33a6,
                         KITRAP07_JNE=0x47bc69, NPX_ORIG=0x47be9f, NPX_RAISE=0x47bd8e, NPX_AV=0x47bed0,
                         DISPATCH0=0x47aa13, TRAP_EXIT=0x47a8b4,
                         THRINIT_SITE=0x42b82c, THRINIT_RET=0x42b83a),
    'ntkrnlmp.exe': dict(BUGCHECK_JNE=0x5fd3de, IDT6_HANDLER=0x5fba88, KITRAP06=0x4809e0,
                         MMACCESSFAULT=0x4551aa, KE386CALLBIOS=0x512280, SEH_PROLOG=0x4795c4,
                         CX8_JS=0x5fd58e, CX8_BACK=0x5fd568,
                         KITRAP07_JNE=0x4810d7, NPX_ORIG=0x4812e4, NPX_RAISE=0x4811d1, NPX_AV=0x481316,
                         DISPATCH0=0x47fe2b, TRAP_EXIT=0x47fcc8,
                         THRINIT_SITE=0x42e87e, THRINIT_RET=0x42e88c),
}

def up(x, a):
    return (x + a - 1) // a * a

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
    out = os.path.join(here, f'lh5001_emu_{name}.bin')
    args = [NASM, '-f', 'bin', '-DXP', '-DSRV03', '-DMPDIRTY', f'-DORIGIN={origin:#x}', f"-DKITRAP06={k['KITRAP06']:#x}",
            f"-DMMACCESSFAULT={k['MMACCESSFAULT']:#x}", f"-DKE386CALLBIOS={k['KE386CALLBIOS']:#x}",
            f"-DSEH_PROLOG={k['SEH_PROLOG']:#x}", '-DX87', '-I', X87DIR + os.sep]
    args += [f'-D{x}={k[x]:#x}' for x in ('NPX_ORIG', 'NPX_RAISE', 'NPX_AV', 'DISPATCH0', 'TRAP_EXIT', 'THRINIT_RET')]
    args += [os.path.join(here, 'emu486.asm'), '-o', out]
    args[3:3] = [f'-D{x}' for x in os.environ.get('EMU_DEFS', '').split()]   # debug builds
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
