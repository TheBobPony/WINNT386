"""Assemble emu486.asm for the Windows Server 2003 R2 SP2 kernels and print KERNELS entries.
usage: python -I srv03_build_emu.py <dir with ntoskrnl.exe, ntkrnlmp.exe>
Builds with -DXP -DSRV03: the XP code paths, plus Server 2003's KTHREAD layout."""
import sys, os, struct, subprocess, hashlib, base64
here = os.path.dirname(os.path.abspath(__file__))
NASM = os.environ.get('NASM') or 'nasm'
X87DIR = os.path.join(here, 'x87')

K = {
    'ntoskrnl.exe': dict(BUGCHECK_JE=0x62340a, IDT6_HANDLER=0x620a6c, KITRAP06=0x424a86,
                         MMACCESSFAULT=0x429159, KE386CALLBIOS=0x4c94f7, SEH_PROLOG=0x4271f3,
                         CX8_JNS=0x623512, CX8_BACK=0x6234ec,
                         KITRAP07_JNE=0x425165, NPX_ORIG=0x4253a0, NPX_RAISE=0x42528a, NPX_AV=0x4253d0,
                         DISPATCH0=0x423f1f, TRAP_EXIT=0x423dbc,
                         THRINIT_JE=0x4465b5, THRINIT_ORIG=0x455fef, THRINIT_RET=0x4465ee),
    'ntkrnlmp.exe': dict(BUGCHECK_JE=0x624999, IDT6_HANDLER=0x62b3ac, KITRAP06=0x4351fe,
                         MMACCESSFAULT=0x4474ad, KE386CALLBIOS=0x4e52b9, SEH_PROLOG=0x43dd3f,
                         CX8_JNS=0x624aa1, CX8_BACK=0x624a7b,
                         KITRAP07_JNE=0x4358ed, NPX_ORIG=0x435aff, NPX_RAISE=0x4359e7, NPX_AV=0x435b30,
                         DISPATCH0=0x434649, TRAP_EXIT=0x4344e2,
                         THRINIT_JE=0x450741, THRINIT_ORIG=0x45c7a2, THRINIT_RET=0x45077a),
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
    out = os.path.join(here, f'srv03_emu_{name}.bin')
    args = [NASM, '-f', 'bin', '-DXP', '-DSRV03', f'-DORIGIN={origin:#x}', f"-DKITRAP06={k['KITRAP06']:#x}",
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
