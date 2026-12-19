; stage1.asm - WINNT386 CD boot floppy, boot sector.
; Loads stage 2 (S2SECT sectors, starting at the second sector of track 0, head 0) to
; 0800:0000 and jumps to it with DL = the boot drive. Stage 2 must fit in track 0 head 0
; (14 sectors or fewer), so the same code works on 1.2 MB and 1.44 MB disks.
;
; The disk is an ordinary, empty FAT12 floppy: stage 2 lives in its reserved sectors.
; (Windows 2000 / XP Setup started from CD looks for WINNT.SIF on drive A:, and hangs
; on a floppy without a FAT file system.)
; nasm -f bin -DS2SECT=n [-DF1200] stage1.asm -o stage1.bin
BITS 16
ORG 0x7C00

        jmp     short start
        nop
        db      'WINNT386'              ; OEM name
        dw      512                     ; bytes per sector
        db      1                       ; sectors per cluster
        dw      1 + S2SECT              ; reserved sectors: this one and stage 2
        db      2                       ; FATs
        dw      224                     ; root directory entries
%ifdef F1200
        dw      2400                    ; sectors
        db      0xF9                    ; media
        dw      7                       ; sectors per FAT
        dw      15                      ; sectors per track
%else
        dw      2880
        db      0xF0
        dw      9
        dw      18
%endif
        dw      2                       ; heads
        dd      0                       ; hidden sectors
        dd      0                       ; sectors (32-bit)
        db      0                       ; drive number
        db      0
        db      0x29                    ; extended boot signature
        dd      0x386CD386              ; serial number
        db      'WINNT386 CD'           ; volume label (11)
        db      'FAT12   '

start:
        cli
        xor     ax, ax
        mov     ds, ax
        mov     ss, ax
        mov     sp, 0x7C00
        sti
        cld
        mov     [drive], dl
        mov     si, msg_load
        call    print
        mov     di, 5                   ; tries
.read:  mov     ax, 0x0800
        mov     es, ax
        xor     bx, bx
        mov     ax, 0x0200 | S2SECT     ; read S2SECT sectors
        mov     cx, 0x0002              ; cylinder 0, sector 2
        xor     dh, dh                  ; head 0
        mov     dl, [drive]
        int     0x13
        jnc     .ok
        xor     ah, ah                  ; reset and retry
        mov     dl, [drive]
        int     0x13
        dec     di
        jnz     .read
        mov     si, msg_err
        call    print
.halt:  hlt
        jmp     .halt
.ok:    mov     dl, [drive]
        jmp     0x0800:0x0000

print:  lodsb
        test    al, al
        jz      .r
        mov     ah, 0x0E
        mov     bx, 7
        int     0x10
        jmp     print
.r:     ret

drive:    db 0
msg_load: db 'WINNT386 CD boot', 0
msg_err:  db 13, 10, 'Floppy read error.', 0

        times 510 - ($ - $$) db 0
        dw 0xAA55
