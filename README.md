# WINNT386

Patches that let **Windows NT 4.0, Windows 2000, Windows XP, Windows Server 2003** and the
pre-release **Windows "Longhorn" build 5001** install and run on an **Intel 80386** CPU, with
or without a 387 math coprocessor.

| | | |
|:-:|:-:|:-:|
| ![Windows NT 4.0 SP6 on a 386](screenshots/nt4-on-386.png) | ![Windows 2000 SP4 on a 386](screenshots/win2000-on-386.png) | ![Windows XP SP3 on a 386](screenshots/winxp-on-386.png) |
| Windows NT 4.0 SP6 | Windows 2000 SP4 | Windows XP SP3 |
| ![Windows XP SP3 Japanese on a 386](screenshots/winxp-ja-on-386.png) | ![Windows Server 2003 R2 SP2 on a 386](screenshots/srv2003-on-386.png) | ![Windows Longhorn build 5001 on a 386](screenshots/longhorn5001-on-386.png) |
| Windows XP SP3 (Japanese) | Windows Server 2003 R2 SP2 | "Longhorn" build 5001 |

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
- **Emulates the FPU (Windows 2000 and later).** A 386 often came without a 387.
  NT 4.0 has a floating-point emulator built in, but the later versions don't, so they stop
  with `TRAP_CAUSE_UNKNOWN` at the first floating-point instruction. WINNT386 adds a
  complete x87 emulator to their kernels. It was checked against a real FPU on more than
  700,000 test cases, with bit-identical results. With a 387 installed the emulator never
  runs.

Everything runs in the patched kernel. The rest of Windows is left as it shipped.

## Supported versions

Each script is made for one build of Windows, listed below. It works on that build's CD in
any language, not just the English one. Instead of checking whole files by hash, it checks
the code it changes: in the kernels, every address the patch and the emulator use must hold
the expected bytes; in `WINNT.EXE` and `SETUPLDR.BIN`, each patched piece of code must occur
exactly once. If anything doesn't match, the script stops without writing a patched file.
The Japanese Windows 2000 SP4 and XP SP3 CDs were patched this way; the patched kernels have
exactly the same code changes as the English ones.

| Script | Windows version | CD image |
|---|---|---|
| `nt4_386_patch.py` | NT 4.0 Workstation, SP6 slipstreamed | `WinNT4EN_SP6.NT4ALIVE.iso` |
| `w2k_386_patch.py` | 2000 Professional SP4 (5.00.2195.6717) | `5.00.2195.6717_x86fre_client-professional_retail_en-us-ZRMPFPP_EN.iso` |
| `xp_386_patch.py`  | XP Professional SP3 (5.1.2600.5512), VL | `en_windows_xp_professional_with_service_pack_3_x86_cd_vl_x14-73974.iso` |
| `srv03_386_patch.py` | Server 2003 R2 Datacenter SP2 (5.2.3790.3959), VL, CD 1 | `en_win_srv_2003_r2_datacenter_with_sp2_vl_cd1_x13-46616.iso` |
| `lh5001_386_patch.py` | "Longhorn" build 5001 Professional (6.0.5001.0.winmain.040927-1610), pre-release | `6.0.5001.0.winmain.040927-1610_x86fre_client-professional_retail_en-us-LB1PFRE_EN.iso` |

Build 5001 is a 2004 Longhorn build, made after the project was restarted on the Server 2003
code base. It still has the XP-style text-mode Setup. Besides the usual changes, its patch
also:

- removes the `/debug` boot option its Setup and installed system use. With no debugger
  attached, the first breakpoint would stop the machine for good on a blank blue screen.
- fixes a hang in text-mode Setup. Its multiprocessor kernel marks a page writable only on
  the first write fault, but a kernel-mode write on a 386 ignores write protection and gets
  there first. User-mode writes to that page then faulted forever. The fault handler hook
  now marks such pages writable.

## How to use

You need **Python 3** and a **Windows** PC to run the scripts. The Windows 2000 and later
scripts use Windows' own `expand.exe` and `makecab.exe`. Your original ISO is never
modified; the scripts write a patched copy.

1. Patch the CD image:

   ```powershell
   python nt4_386_patch.py iso WinNT4EN_SP6.NT4ALIVE.iso nt4-386.iso
   python w2k_386_patch.py iso 5.00.2195.6717_x86fre_client-professional_retail_en-us-ZRMPFPP_EN.iso win2000-386.iso
   python xp_386_patch.py  iso en_windows_xp_professional_with_service_pack_3_x86_cd_vl_x14-73974.iso winxp-386.iso
   python srv03_386_patch.py iso en_win_srv_2003_r2_datacenter_with_sp2_vl_cd1_x13-46616.iso srv2003-386.iso
   python lh5001_386_patch.py iso 6.0.5001.0.winmain.040927-1610_x86fre_client-professional_retail_en-us-LB1PFRE_EN.iso lh5001-386.iso
   ```

2. Install. There are two tested routes:
   - Boot the CD directly with the CD boot floppy (below). Server 2003, build 5001 and the
     Japanese XP CD were installed this way. Build 5001's CD has no `WINNT.EXE`, so this is
     the only way to install it.
   - Or boot the 386 from a DOS boot floppy with CD-ROM drivers (for example a Windows 98
     boot disk), on a hard disk that has already been partitioned and formatted with FAT,
     and run `I386\WINNT.EXE` from the patched CD.

   Setup then continues as usual: text mode, then GUI mode.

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

Tested in 86Box with the patched NT 4.0, 2000, XP, Server 2003 and build 5001 CDs on a
CD-ROM drive set as primary slave.

### Recommended hardware

Tested in [86Box](https://86box.net) on a 40 MHz 386DX, both with and without a 387:

- NT 4.0: 32 MB of RAM.
- Windows 2000, XP, Server 2003 and build 5001: 64 MB of RAM, which is as much as most
  386 boards take. Expect heavy paging, especially with Server 2003 and build 5001.

Setup checks how much memory there is. The XP, Server 2003 and build 5001 scripts lower
that limit (`RequiredMemory` in `TXTSETUP.SIF`) to 30 MB, from 64 MB (XP, 5001) and 128 MB
(Server 2003), so Setup also starts on a 32 MB 386, which reports a little under 32 MB.
Windows 2000 Setup already asks for less than 32 MB. Installs with less than 64 MB have not
been tested.

## Rebuilding

You only need this if you change the assembly code. The built handlers are already embedded
in the scripts. To rebuild, you need [NASM](https://nasm.us); set the `NASM` environment
variable to `nasm.exe`.

| File | Contents |
|---|---|
| `emu486.asm` | 486 instruction emulator and the copy-on-write hooks (all versions) |
| `x87/x87core.asm` | the x87 FPU emulator |
| `x87/x87glue.asm` | connects the FPU emulator to the Windows 2000 and later kernels |
| `x87/test_x87.py` | compares the FPU emulator with the host's real FPU, test case by test case |
| `w2k_build_emu.py`, `xp_build_emu.py`, `srv03_build_emu.py`, `lh5001_build_emu.py` | assemble the handlers and print the entries to paste into the scripts |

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
  takes hours. Server 2003 and build 5001 are slower still: the first sign-in on build 5001
  took about half an hour. Without a 387, floating-point-heavy programs are far slower.
- **Only the builds above work.** Other languages of those builds should work; other
  service packs, and kernels updated by hotfixes, don't. The scripts stop if the code at
  a patch spot doesn't match. Of the other languages, Japanese XP SP3 has been installed
  and booted on a 386 (in 86Box); Japanese 2000 SP4 has been patched but not boot-tested.
- **Server 2003 and build 5001 were tested only with a 387.** Both were installed and
  booted on a 386DX-40 with a 387 and 64 MB. Their FPU emulator is the same as XP's, but
  they have not been run without a 387.
- **Build 5001 is a pre-release build.** It is unstable on any CPU. Problems that also
  happen on a Pentium are not WINNT386 problems.
- **Tested only in 86Box.** The tested machines were the "exp4349" and "award495" 386
  boards. Real hardware has not been tested.
- **The FPU emulator covers 32-bit user-mode programs only.** Floating-point code in DOS and
  16-bit programs under NTVDM, and in kernel-mode drivers, is not emulated. Without a 387,
  it fails the way it would on an unpatched system.
- **No PAE kernels.** A 386 has no PAE, so `ntkrnlpa.exe` and `ntkrpamp.exe` are left
  unpatched. Don't use the `/PAE` boot switch.
  `xp_386_patch.py` are the boot-tested builds. Rebuilding them from today's `x87glue.asm`
  gives slightly different bytes that do the same thing. That rebuild has not been
  boot-tested yet.

## License

[MIT](LICENSE). This project contains no Microsoft code: the scripts patch your own copy of
Windows, which you need a license for.
