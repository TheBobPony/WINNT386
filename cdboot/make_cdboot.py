"""Build the WINNT386 CD boot floppy: a 1.44 MB (or 1.2 MB) disk image that finds an
ATAPI CD-ROM drive and boots the CD in it (El Torito, no emulation), for PCs whose BIOS
cannot boot from CD.

The image is an ordinary, empty FAT12 floppy (the boot code sits in its boot sector and
reserved sectors), so files such as WINNT.SIF can still be copied onto it.

usage: python make_cdboot.py [cdboot.img] [--1200]
Needs NASM (set the NASM environment variable to nasm.exe if it is not on PATH).
Set CDBOOT_DEFS=DEBUG for a build that traces INT 13h calls to CMOS 40h-4Bh.
Write the image to a floppy with any raw-image tool (for example RawWrite or dd)."""
import os, subprocess, sys, tempfile

here = os.path.dirname(os.path.abspath(__file__))
NASM = os.environ.get('NASM') or 'nasm'
args = [a for a in sys.argv[1:] if not a.startswith('--')]
out = args[0] if args else os.path.join(here, 'cdboot.img')
f1200 = '--1200' in sys.argv
size, media, fat_sects = (1228800, 0xF9, 7) if f1200 else (1474560, 0xF0, 9)

def asm(src, *defs):
    with tempfile.TemporaryDirectory() as tmp:
        o = os.path.join(tmp, 'out.bin')
        subprocess.run([NASM, '-f', 'bin', *[f'-D{d}' for d in defs], os.path.join(here, src), '-o', o],
                       check=True)
        return open(o, 'rb').read()

s2 = asm('stage2.asm', *os.environ.get('CDBOOT_DEFS', '').split())
nsect = (len(s2) + 511) // 512
assert nsect <= 14, f'stage 2 is {nsect} sectors; stage 1 reads at most 14 (one track, one head)'
s1 = asm('stage1.asm', f'S2SECT={nsect}', *(['F1200'] if f1200 else []))
assert len(s1) == 512 and s1[510:] == b'\x55\xaa'

fat = bytes([media, 0xFF, 0xFF]) + bytes(fat_sects * 512 - 3)       # empty FAT12
root = b'WINNT386 CD' + bytes([0x08]) + bytes(20)                    # volume label entry
root += bytes(224 * 32 - len(root))
img = s1 + s2 + bytes(nsect * 512 - len(s2)) + fat + fat + root
img += bytes(size - len(img))
open(out, 'wb').write(img)
print(f'{out}: {size} bytes, FAT12, stage 2 {len(s2)} bytes ({nsect} reserved sectors)')
