# WINNT386

Patches that let **Windows NT 4.0, Windows 2000 and Windows XP** install and run on an
**Intel 80386** CPU, with or without a 387 math coprocessor.

| | | |
|:-:|:-:|:-:|
| ![Windows NT 4.0 SP6 on a 386](screenshots/nt4-on-386.png) | ![Windows 2000 SP4 on a 386](screenshots/win2000-on-386.png) | ![Windows XP SP3 on a 386](screenshots/winxp-on-386.png) |
| Windows NT 4.0 SP6 | Windows 2000 SP4 | Windows XP SP3 |

## What and why

Windows NT 3.51 was the last version of NT that ran on a 386. Starting with NT 4.0, Windows
needs a 486 or better. Setup refuses to run on a 386, and the kernel stops with
`UNSUPPORTED_PROCESSOR` at boot.

The 486 added only a few instructions. Windows uses six of them (CMPXCHG, XADD, BSWAP,
INVLPG, INVD and WBINVD), plus CMPXCHG8B, which first appeared on the Pentium. So the
question was: how much would it take to make the newer versions run on a 386 anyway? Not
much, it turns out. Each script patches the setup files and the kernel on the install CD,
and makes four changes:

- **Removes the CPU checks** in DOS Setup (`WINNT.EXE`), the setup loader and the kernel.
- **Emulates the missing instructions.** A small handler added to the kernel catches the
  "invalid opcode" fault a 386 raises for them and carries out the instruction in software.
- **Works around missing write protection.** A 386 lacks the CR0.WP bit, so the kernel can
  write straight through read-only, copy-on-write pages. Two kernel hooks make Windows
  behave the way it does on a 486.
- **Emulates the FPU (Windows 2000 and XP).** A 386 often came without a 387. NT 4.0 has
  a floating-point emulator built in, but Windows 2000 and XP don't, so they stop with
  `TRAP_CAUSE_UNKNOWN` at the first floating-point instruction. WINNT386 adds a complete
  x87 emulator to their kernels. It was checked against a real FPU on more than 700,000
  test cases, with bit-identical results. With a 387 installed the emulator never runs.

Everything runs in the patched kernel. The rest of Windows is left as it shipped.

## Supported versions

Each script accepts only one exact CD image, and it checks every file by SHA-1 before
changing anything.

| Script | Windows version | CD image |
|---|---|---|
| `nt4_386_patch.py` | NT 4.0 Workstation, SP6 slipstreamed | `WinNT4EN_SP6.NT4ALIVE.iso` |
| `w2k_386_patch.py` | 2000 Professional SP4 (5.00.2195.6717) | `5.00.2195.6717_x86fre_client-professional_retail_en-us-ZRMPFPP_EN.iso` |
| `xp_386_patch.py`  | XP Professional SP3 (5.1.2600.5512), VL | `en_windows_xp_professional_with_service_pack_3_x86_cd_vl_x14-73974.iso` |

## How to use

You need **Python 3** and a **Windows** PC to run the scripts. The Windows 2000 and XP
scripts use Windows' own `expand.exe` and `makecab.exe`. Your original ISO is never
modified; the scripts write a patched copy.

1. Patch the CD image:

   ```powershell
   python nt4_386_patch.py iso WinNT4EN_SP6.NT4ALIVE.iso nt4-386.iso
   python w2k_386_patch.py iso 5.00.2195.6717_x86fre_client-professional_retail_en-us-ZRMPFPP_EN.iso win2000-386.iso
   python xp_386_patch.py  iso en_windows_xp_professional_with_service_pack_3_x86_cd_vl_x14-73974.iso winxp-386.iso
   ```

2. Install. This is the tested route:
   - Boot the 386 from a DOS boot floppy with CD-ROM drivers (for example a Windows 98
     boot disk), on a hard disk that has already been partitioned and formatted with FAT.
   - Run `I386\WINNT.EXE` from the patched CD.
   - Setup then continues as usual: text mode, then GUI mode.

3. To patch a kernel that is already installed (for example to update an existing install
   to a newer WINNT386 build):

   ```powershell
   python xp_386_patch.py kernel ntoskrnl.exe ntoskrnl-386.exe
   ```

   Pass the original, unpatched `ntoskrnl.exe` or `ntkrnlmp.exe` from the CD, then copy the
   output over `\WINDOWS\SYSTEM32\NTOSKRNL.EXE` (`\WINNT\...` on NT 4.0 and 2000).

### Booting the CD from a floppy

386 BIOSes cannot boot from CD. `cdboot\cdboot.img` is a 1.44 MB floppy image that does
it for them. It finds the IDE/ATAPI CD-ROM drive (any of the four positions on the two
standard IDE channels), then boots the CD the same way a CD-bootable BIOS would (El Torito,
no emulation). Setup starts straight from the CD, with no DOS boot disk and no `WINNT.EXE`.

- Write `cdboot.img` to a floppy with any raw image writer, or attach it to the emulator's
  floppy drive. Leave the floppy in the drive while Setup runs. Setup also reads drive A:
  (for an answer file), so it must find a readable disk there. The image is an ordinary,
  empty FAT12 disk, so you can copy a `WINNT.SIF` onto it.
- If there is no CD drive, no disc, or the disc is not bootable, it says so and boots the
  hard disk after a key press.
- To rebuild it (needs NASM): `python cdboot\make_cdboot.py [out.img] [--1200]`.
  `--1200` makes a 1.2 MB 5.25" image.

Tested in 86Box with the patched NT 4.0, 2000 and XP CDs on a CD-ROM drive set as
primary slave.

### Recommended hardware

Tested in [86Box](https://86box.net) on a 40 MHz 386DX, both with and without a 387:

- NT 4.0: 32 MB of RAM.
- Windows 2000 and XP: 64 MB of RAM. XP Setup wants about 48 MB; the patched
  `TXTSETUP.SIF` asks for 48 MB instead of 64 MB, because a 64 MB 386 reports a little
  under 64.

## Rebuilding

You only need this if you change the assembly code. The built handlers are already embedded
in the scripts. To rebuild, you need [NASM](https://nasm.us); set the `NASM` environment
variable to `nasm.exe`.

| File | Contents |
|---|---|
| `emu486.asm` | 486 instruction emulator and the copy-on-write hooks (all three versions) |
| `x87/x87core.asm` | the x87 FPU emulator |
| `x87/x87glue.asm` | connects the FPU emulator to the Windows 2000 and XP kernels |
| `x87/test_x87.py` | compares the FPU emulator with the host's real FPU, test case by test case |
| `w2k_build_emu.py`, `xp_build_emu.py` | assemble the handlers and print the entries to paste into the scripts |

```powershell
$env:NASM = 'C:\path\to\nasm.exe'
python x87\test_x87.py '*' 2000 1    # every instruction, 2000 random cases each, seed 1
python xp_build_emu.py <folder with the original ntoskrnl.exe and ntkrnlmp.exe>
```

The FPU test builds a small test program, `x87test.exe`. Microsoft Defender sometimes
flags it as a false positive when only a few test cases are built; larger runs are not
affected. Set `X87_SCRATCH` to a scratch folder to keep the test's temporary files out
of the project.

## Known issues

- **It's slow.** A 386 at 40 MHz takes many minutes to boot Windows 2000 or XP, and Setup
  takes hours. Without a 387, floating-point-heavy programs are far slower still.
- **Only the exact ISOs above work.** Other languages, editions and service packs, and
  Windows Server 2003, are not supported. The scripts stop if a file's SHA-1 doesn't match.
- **Tested only in 86Box.** The tested machines were the "exp4349" and "award495" 386
  boards. Real hardware has not been tested.
- **The FPU emulator covers 32-bit user-mode programs only.** Floating-point code in DOS and
  16-bit programs under NTVDM, and in kernel-mode drivers, is not emulated. Without a 387,
  it fails the way it would on an unpatched system.
- **No PAE kernels.** A 386 has no PAE, so `ntkrnlpa.exe` and `ntkrpamp.exe` are left
  unpatched. Don't use the `/PAE` boot switch.
- **The embedded XP handlers predate a refactor.** The XP handlers embedded in
  `xp_386_patch.py` are the boot-tested builds. Rebuilding them from today's `x87glue.asm`
  gives slightly different bytes that do the same thing. That rebuild has not been
  boot-tested yet.

## License

[MIT](LICENSE). This project contains no Microsoft code: the scripts patch your own copy of
Windows, which you need a license key for.
