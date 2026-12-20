"""Assemble emu486.asm for the Windows XP SP3 kernels and print KERNELS entries.
usage: python -I xp_build_emu.py <dir with ntoskrnl.exe, ntkrnlmp.exe>"""
import sys, os, struct, subprocess, hashlib, base64
here = os.path.dirname(os.path.abspath(__file__))
NASM = os.environ.get('NASM') or os.path.join(here, '..', 'nasm-dl', 'nasm-2.16.03', 'nasm.exe')
X87DIR = os.path.join(here, 'x87')

K = {
    'ntoskrnl.exe': dict(BUGCHECK_JE=0x5d7ea9, IDT6_HANDLER=0x5dd530, KITRAP06=0x408d02,
                         MMACCESSFAULT=0x411e70, KE386CALLBIOS=0x4e07b2, SEH_PROLOG=0x40b43b,
                         CX8_JNS=0x5d8013, CX8_BACK=0x5d7fed,
                         KITRAP07_JNE=0x4093e2, NPX_ORIG=0x40963b, NPX_RAISE=0x409510, NPX_AV=0x40966b,
                         DISPATCH0=0x4081c7, TRAP_EXIT=0x40805c,
                         THRINIT_JE=0x421b83, THRINIT_ORIG=0x446d0a, THRINIT_RET=0x421bbe),
    'ntkrnlmp.exe': dict(BUGCHECK_JE=0x5eae4d, IDT6_HANDLER=0x5ed12c, KITRAP06=0x407f0a,
                         MMACCESSFAULT=0x411969, KE386CALLBIOS=0x4d64fe, SEH_PROLOG=0x40be73,
                         CX8_JNS=0x5eafb7, CX8_BACK=0x5eaf91,
                         KITRAP07_JNE=0x4085fe, NPX_ORIG=0x40882e, NPX_RAISE=0x408701, NPX_AV=0x40885f,
                         DISPATCH0=0x407385, TRAP_EXIT=0x407219,
                         THRINIT_JE=0x422ec1, THRINIT_ORIG=0x44b91c, THRINIT_RET=0x422efc),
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
    out = os.path.join(here, f'xp_emu_{name}.bin')
    args = [NASM, '-f', 'bin', '-DXP', f'-DORIGIN={origin:#x}', f"-DKITRAP06={k['KITRAP06']:#x}",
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
