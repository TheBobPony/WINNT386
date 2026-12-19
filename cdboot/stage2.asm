; stage2.asm - WINNT386 CD boot floppy, stage 2 (loaded at 0800:0000 by stage 1).
;
; For PCs whose BIOS cannot boot from CD (a 386 or 486 BIOS):
;   1. moves itself to the top of conventional memory (lowering the BIOS memory size, so
;      nothing loaded later overwrites it)
;   2. finds an ATAPI CD-ROM drive on the primary or secondary IDE channel
;   3. reads the CD's El Torito boot catalog and loads its no-emulation boot image (the
;      way Windows NT 4.0 / 2000 / XP CDs boot)
;   4. hooks INT 13h so the CD answers as BIOS drive E0h with the El Torito / EDD calls a
;      CD boot loader uses: 41h, 42h (extended read, 2048-byte sectors), 48h, 4Bh
;   5. starts the boot image with DL = E0h
; With no drive or no bootable CD, it offers to boot the first hard disk instead.
; The drive is run in PIO mode by polling; nothing here needs a 486.
;
; nasm -f bin stage2.asm -o stage2.bin
BITS 16
ORG 0

CD_DRIVE  equ 0xE0
MAX_XFER  equ 16                        ; CD sectors per READ(10)
SCRATCH   equ 0x1000                    ; segment for the catalog etc. before booting
TMO_CMD   equ 182                       ; ticks (55 ms): 10 s for a command (spin-up)
TMO_PROBE equ 9                         ; 0.5 s while looking for drives

start:
        cld
        push    cs
        pop     ds
        mov     [boot_drv], dl
        ; move to the top of conventional memory
        int     0x12                    ; AX = KB of base memory
        sub     ax, RES_KB
        push    ds
        push    word 0x40
        pop     ds
        mov     [0x13], ax
        pop     ds
        shl     ax, 6                   ; KB -> paragraphs
        mov     es, ax
        xor     si, si
        xor     di, di
        mov     cx, (res_end - start + 1) / 2
        rep     movsw
        push    es
        push    word main
        retf

main:
        push    cs
        pop     ds
        push    cs
        pop     es
        sti
        mov     si, msg_banner
        call    print

        ; ---- look for an ATAPI CD-ROM drive
        mov     bx, ports
.probe: mov     ax, [bx]
        test    ax, ax
        jz      no_drive
        mov     [io_base], ax
        mov     ax, [bx+2]
        mov     [io_ctrl], ax
        mov     al, [bx+4]
        mov     [dev_sel], al
        push    bx
        call    probe
        pop     bx
        jnc     found
        add     bx, 8
        jmp     .probe

found:
        mov     si, msg_found
        call    print
        mov     si, [bx+6]
        call    print
        mov     si, msg_colon
        call    print
        call    print_model
        mov     si, msg_crlf
        call    print

        ; ---- El Torito: boot record volume descriptor (sector 17), then the catalog
        mov     ax, SCRATCH
        mov     es, ax
        xor     di, di
        mov     dword [rd_lba], 17
        mov     word [rd_cnt], 1
        mov     byte [tries], 40        ; up to ~10 s for the disc to spin up
        call    read_retry
        jc      no_disc
        mov     ax, SCRATCH             ; read_retry leaves es:di past the data
        mov     es, ax
        cmp     dword [es:1], 'CD00'
        jne     not_boot
        cmp     byte [es:0], 0
        jne     not_boot
        cmp     dword [es:7], 'EL T'
        jne     not_boot
        mov     eax, [es:0x47]
        mov     [rd_lba], eax
        xor     di, di
        mov     byte [tries], 4
        call    read_retry
        jc      no_disc
        mov     ax, SCRATCH
        mov     es, ax
        cmp     byte [es:0], 1          ; validation entry
        jne     not_boot
        cmp     word [es:0x1E], 0xAA55
        jne     not_boot
        cmp     byte [es:0x20], 0x88    ; initial entry: bootable
        jne     not_boot
        cmp     byte [es:0x21], 0       ; no emulation
        jne     emul
        mov     ax, [es:0x22]           ; load segment (0 = 07C0h)
        test    ax, ax
        jnz     .seg
        mov     ax, 0x07C0
.seg:   mov     [load_seg], ax
        mov     ax, [es:0x26]           ; 512-byte sectors to load
        test    ax, ax
        jnz     .cnt
        inc     ax
.cnt:   mov     [load_cnt], ax
        mov     eax, [es:0x28]          ; image LBA
        mov     [image_lba], eax

        call    read_capacity

        ; ---- load the boot image
        mov     ax, [load_cnt]
        add     ax, 3
        shr     ax, 2                   ; CD sectors
        mov     [rd_cnt], ax
        mov     eax, [image_lba]
        mov     [rd_lba], eax
        mov     es, [load_seg]
        xor     di, di
        mov     byte [tries], 4
        call    read_retry
        jc      no_disc

        ; ---- hook INT 13h
        cli
        xor     ax, ax
        mov     es, ax
        mov     eax, [es:0x13*4]
        mov     [old13], eax
        mov     word [es:0x13*4], int13
        mov     [es:0x13*4+2], cs
        sti

        mov     si, msg_boot
        call    print
        mov     dl, CD_DRIVE
        mov     ax, [load_seg]
        cmp     ax, 0x07C0
        jne     .far
        push    word 0                  ; 0000:7C00, as most BIOSes start it
        push    word 0x7C00
        retf
.far:   push    ax
        push    word 0
        retf

no_drive:
        mov     si, msg_nodrive
        jmp     fallback
no_disc:
        mov     si, msg_nodisc
        jmp     fallback
not_boot:
        mov     si, msg_notboot
        jmp     fallback
emul:
        mov     si, msg_emul
fallback:
        call    print
        mov     si, msg_hd
        call    print
        xor     ah, ah
        int     0x16
        push    word 0x40               ; give the memory back
        pop     es
        add     word [es:0x13], RES_KB
        xor     ax, ax
        mov     es, ax
        mov     bx, 0x7C00
        mov     ax, 0x0201
        mov     cx, 1
        mov     dx, 0x0080
        int     0x13
        jc      .fail
        cmp     word [es:0x7DFE], 0xAA55
        jne     .fail
        mov     dl, 0x80
        jmp     0:0x7C00
.fail:  mov     si, msg_hdfail
        call    print
.h:     hlt
        jmp     .h

; ------------------------------------------------------------------ console
print:                                  ; ds:si = ASCIIZ
        push    ax
        push    bx
        push    si
.l:     lodsb
        test    al, al
        jz      .r
        mov     ah, 0x0E
        mov     bx, 7
        int     0x10
        jmp     .l
.r:     pop     si
        pop     bx
        pop     ax
        ret

print_model:                            ; model string from IDENTIFY PACKET DEVICE
        push    es
        mov     ax, SCRATCH
        mov     es, ax
        mov     si, 0x800 + 27 * 2
        mov     cx, 20
        xor     dx, dx                  ; trailing spaces pending
.w:     mov     ax, [es:si]
        xchg    al, ah
        call    .ch
        mov     al, ah
        call    .ch
        add     si, 2
        loop    .w
        pop     es
        ret
.ch:    cmp     al, ' '
        jne     .nsp
        inc     dx
        ret
.nsp:   push    ax
        push    bx
        test    al, al
        jz      .skip
.sp:    test    dx, dx                  ; emit spaces held back (drops trailing ones)
        jz      .put
        push    ax
        mov     ax, 0x0E20
        mov     bx, 7
        int     0x10
        pop     ax
        dec     dx
        jmp     .sp
.put:   mov     ah, 0x0E
        mov     bx, 7
        int     0x10
.skip:  pop     bx
        pop     ax
        ret

; ------------------------------------------------------------------ resident part
; Everything from here to res_end stays in memory (the INT 13h handler and the ATAPI
; code it uses). The code above it is copied too but not needed after the boot.

ports:  dw 0x1F0, 0x3F6, 0x00A0, s_pm
        dw 0x1F0, 0x3F6, 0x00B0, s_ps
        dw 0x170, 0x376, 0x00A0, s_sm
        dw 0x170, 0x376, 0x00B0, s_ss
        dw 0

int13:
%ifdef DEBUG
        push    ax                      ; CMOS 49h: AH, 4Ah: DL, 4Bh: calls (any drive)
        mov     al, 0x49
        out     0x70, al
        mov     al, ah
        out     0x71, al
        mov     al, 0x4A
        out     0x70, al
        mov     al, dl
        out     0x71, al
        inc     byte [cs:dbg_all]
        mov     al, 0x4B
        out     0x70, al
        mov     al, [cs:dbg_all]
        out     0x71, al
        pop     ax
%endif
        cmp     dl, CD_DRIVE
        je      .ours
        jmp     far [cs:old13]
.ours:  sti
        push    ds
        push    es
        pushad
        mov     bp, sp                  ; [bp+28] eax, [bp+16] ebx, [bp+24] ecx, [bp+20] edx,
        push    cs                      ; [bp+4] esi, [bp+0] edi, [bp+32] es, [bp+34] ds,
        pop     ds                      ; [bp+40] flags
        cld
%ifdef DEBUG
        call    dbg_call
%endif
        mov     ah, [bp+29]
        cmp     ah, 0x42
        je      f42
        cmp     ah, 0x41
        je      f41
        cmp     ah, 0x48
        je      f48
        cmp     ah, 0x4B
        je      f4b
        cmp     ah, 0x00                ; reset
        je      ok
        cmp     ah, 0x01                ; last status
        je      ok
        cmp     ah, 0x44                ; verify
        je      ok
        cmp     ah, 0x47                ; seek
        je      ok
        mov     al, 0x01                ; invalid function
        jmp     fail

ok:     mov     byte [bp+29], 0
        and     word [bp+40], 0xFFFE
        jmp     iret13
fail:   mov     [bp+29], al
        or      word [bp+40], 1
iret13: popad
        pop     es
        pop     ds
        iret

f41:    cmp     word [bp+16], 0x55AA
        jne     .no
        mov     word [bp+16], 0xAA55
        mov     word [bp+24], 1         ; fixed disk access subset
        mov     byte [bp+29], 0x21      ; EDD 1.1
        and     word [bp+40], 0xFFFE
        jmp     iret13
.no:    mov     al, 0x01
        jmp     fail

f42:    mov     es, [bp+34]             ; caller's ds:si = disk address packet
        mov     si, [bp+4]
        mov     cx, [es:si+2]           ; blocks
        mov     di, [es:si+4]           ; buffer
        mov     ax, [es:si+6]
        mov     edx, [es:si+8]          ; LBA (low dword)
        mov     [dap_ptr], si
        mov     [dap_seg], es
        mov     [blk_left], cx
        mov     word [blk_done], 0
        mov     es, ax
.next:  mov     cx, [blk_left]
        jcxz    .done
        cmp     cx, MAX_XFER
        jbe     .n
        mov     cx, MAX_XFER
.n:     mov     [rd_cnt], cx
        mov     [rd_lba], edx
        mov     byte [tries], 4
        push    cx
        push    edx
        call    read_retry
        pop     edx
        pop     cx
        jc      .err
        movzx   ecx, cx
        add     edx, ecx
        sub     [blk_left], cx
        add     [blk_done], cx
        jmp     .next                   ; read_sectors leaves es:di past the data
.done:  jmp     ok
.err:   les     si, [dap_ptr]
        mov     ax, [blk_done]
        mov     [es:si+2], ax
        mov     al, 0x20                ; controller failure
        jmp     fail

f48:    mov     es, [bp+34]
        mov     di, [bp+4]
        cmp     word [es:di], 0x1A
        jb      .no
        mov     word [es:di], 0x1A
        mov     word [es:di+2], 0x0004  ; removable
        xor     eax, eax
        mov     [es:di+4], eax          ; geometry not given
        mov     [es:di+8], eax
        mov     [es:di+12], eax
        mov     eax, [capacity]
        mov     [es:di+16], eax
        mov     dword [es:di+20], 0
        mov     word [es:di+24], 2048
        jmp     ok
.no:    mov     al, 0x01
        jmp     fail

f4b:    mov     al, [bp+28]             ; 00 terminate emulation, 01 get status
        cmp     al, 1
        ja      .no
        mov     es, [bp+34]
        mov     di, [bp+4]
        mov     byte [es:di], 0x13
        mov     byte [es:di+1], 0       ; no emulation
        mov     byte [es:di+2], CD_DRIVE
        mov     byte [es:di+3], 0       ; controller index
        mov     eax, [image_lba]
        mov     [es:di+4], eax
        xor     ax, ax
        cmp     byte [dev_sel], 0xB0
        jne     .m
        inc     ax                      ; device specification: slave
.m:     mov     [es:di+8], ax
        mov     word [es:di+10], 0
        mov     ax, [load_seg]
        mov     [es:di+12], ax
        mov     ax, [load_cnt]
        mov     [es:di+14], ax
        mov     byte [es:di+16], 0
        mov     word [es:di+17], 0
        jmp     ok
.no:    mov     al, 0x01
        jmp     fail

; ------------------------------------------------------------------ ATAPI (PIO, polled)
delay400:                               ; four reads of the alternate status register
        push    ax
        push    dx
        mov     dx, [io_ctrl]
        in      al, dx
        in      al, dx
        in      al, dx
        in      al, dx
        pop     dx
        pop     ax
        ret

wait_bsy:                               ; -> AL = status, CF = timeout ([tmo] ticks)
        push    es
        push    bx
        push    dx
        xor     bx, bx
        mov     es, bx
        mov     bx, [es:0x46C]
        mov     dx, [io_base]
        add     dx, 7
.l:     in      al, dx
        test    al, 0x80
        jz      .ok
        push    ax
        mov     ax, [es:0x46C]
        sub     ax, bx
        cmp     ax, [tmo]
        pop     ax
        jb      .l
        stc
        jmp     .x
.ok:    clc
.x:     pop     dx
        pop     bx
        pop     es
        ret

select:
        mov     dx, [io_base]
        add     dx, 6
        mov     al, [dev_sel]
        out     dx, al
        jmp     delay400

probe:                                  ; CF = 0 if an ATAPI CD-ROM is there
        mov     word [tmo], TMO_PROBE
        call    wait_bsy
        jc      .no
        call    select
        call    wait_bsy
        jc      .no
        cmp     al, 0xFF                ; nothing on the bus
        je      .no
        mov     dx, [io_base]
        add     dx, 7
        mov     al, 0xA1                ; IDENTIFY PACKET DEVICE
        out     dx, al
        call    delay400
        call    wait_bsy
        jc      .no
        test    al, 0x01
        jnz     .no
        test    al, 0x08
        jz      .no
        push    es
        mov     ax, SCRATCH
        mov     es, ax
        mov     di, 0x800
        mov     cx, 256
        mov     dx, [io_base]
        rep     insw
        mov     ax, [es:0x800]
        pop     es
        mov     bx, ax
        and     bx, 0xC000
        cmp     bx, 0x8000              ; ATAPI device
        jne     .no
        and     ax, 0x1F00
        cmp     ax, 0x0500              ; CD-ROM
        jne     .no
        clc
        ret
.no:    stc
        ret

; packet [pkt] (12 bytes); data to es:di, at most [want] words kept (the rest is read and
; dropped). es:di ends up just past the data, normalised. CF = error.
packet:
%ifdef DEBUG
        mov     ax, 0x0148
        call    dbg_w
%endif
        mov     word [tmo], TMO_CMD
        call    wait_bsy
        jc      .err
        call    select
        call    wait_bsy
        jc      .err
        mov     dx, [io_base]
        inc     dx
        xor     al, al
        out     dx, al                  ; features: PIO
        inc     dx
        out     dx, al                  ; sector count
        inc     dx
        out     dx, al                  ; LBA low
        inc     dx
        out     dx, al                  ; byte count limit 8000h
        inc     dx
        mov     al, 0x80
        out     dx, al
        add     dx, 2
        mov     al, 0xA0                ; PACKET
        out     dx, al
        call    delay400
        call    wait_bsy
        jc      .err
        test    al, 0x01
        jnz     .err
        test    al, 0x08
        jz      .err
        mov     si, pkt
        mov     cx, 6
        mov     dx, [io_base]
        rep     outsw
.data:
%ifdef DEBUG
        mov     ax, 0x0348
        call    dbg_w
%endif
        call    delay400
        call    wait_bsy
        jc      .err
        test    al, 0x01
        jnz     .err
        test    al, 0x08
        jz      .done
        mov     dx, [io_base]
        add     dx, 4
        in      al, dx
        mov     cl, al
        inc     dx
        in      al, dx
        mov     ch, al
        inc     cx
        shr     cx, 1                   ; words in this block
        mov     dx, [io_base]
.blk:   jcxz    .data
        mov     bx, [want]
        test    bx, bx
        jz      .drop
        cmp     bx, cx
        jbe     .a
        mov     bx, cx
.a:     cmp     bx, 1024
        jbe     .b
        mov     bx, 1024
.b:     sub     cx, bx
        sub     [want], bx
        push    cx
        mov     cx, bx
        rep     insw
        pop     cx
        call    norm
        jmp     .blk
.drop:  in      ax, dx
        loop    .drop
        jmp     .data
.done:  cmp     word [want], 0
        jne     .err
%ifdef DEBUG
        mov     ax, 0x0448
        call    dbg_w
%endif
        clc
        ret
.err:
%ifdef DEBUG
        mov     ax, 0x0548
        call    dbg_w
%endif
        stc
        ret

%ifdef DEBUG
; CMOS 40h: last INT 13h AH, 41h-42h: call count, 43h-46h: LBA, 47h: block count,
; 48h: packet phase (1 start, 3 data, 4 done, 5 error)
dbg_w:  push    ax                      ; AL = CMOS index, AH = value
        out     0x70, al
        mov     al, ah
        out     0x71, al
        pop     ax
        ret
dbg_call:
        pushad
        push    es
        mov     ah, [bp+29]
        mov     al, 0x40
        call    dbg_w
        inc     word [dbg_n]
        mov     ah, [dbg_n]
        mov     al, 0x41
        call    dbg_w
        mov     ah, [dbg_n+1]
        mov     al, 0x42
        call    dbg_w
        cmp     byte [bp+29], 0x42
        jne     .x
        mov     es, [bp+34]
        mov     si, [bp+4]
        mov     ebx, [es:si+8]
        mov     al, 0x43
.l:     mov     ah, bl
        call    dbg_w
        shr     ebx, 8
        inc     al
        cmp     al, 0x47
        jb      .l
        mov     ah, [es:si+2]
        call    dbg_w
.x:     pop     es
        popad
        ret
dbg_n:  dw 0
dbg_all: db 0
%endif

norm:                                   ; es:di -> es:(di & 0Fh)
        push    ax
        push    bx
        mov     ax, di
        shr     ax, 4
        mov     bx, es
        add     bx, ax
        mov     es, bx
        and     di, 0x0F
        pop     bx
        pop     ax
        ret

read_sectors:                           ; [rd_cnt] sectors at [rd_lba] -> es:di
        mov     byte [pkt], 0x28        ; READ(10)
        mov     byte [pkt+1], 0
        mov     eax, [rd_lba]
        xchg    al, ah                  ; big-endian (no BSWAP on a 386)
        rol     eax, 16
        xchg    al, ah
        mov     [pkt+2], eax
        mov     byte [pkt+6], 0
        mov     ax, [rd_cnt]
        xchg    al, ah
        mov     [pkt+7], ax
        mov     byte [pkt+9], 0
        mov     word [pkt+10], 0
        mov     ax, [rd_cnt]
        shl     ax, 10                  ; words
        mov     [want], ax
        jmp     packet

read_retry:                             ; read_sectors, up to [tries] times
        push    es
        push    di
.t:     call    read_sectors
        jnc     .ok
        call    sense
        push    es                      ; ~0.25 s between tries
        xor     ax, ax
        mov     es, ax
        mov     ax, [es:0x46C]
.w:     mov     dx, [es:0x46C]
        sub     dx, ax
        cmp     dx, 5
        jb      .w
        pop     es
        pop     di
        pop     es
        push    es
        push    di
        dec     byte [tries]
        jnz     .t
        pop     di
        pop     es
        stc
        ret
.ok:    add     sp, 4                   ; keep es:di past the data
        clc
        ret

sense:                                  ; REQUEST SENSE, clears unit attention etc.
        push    es
        push    di
        push    cs
        pop     es
        mov     di, sense_buf
        mov     dword [pkt], 0x00000003
        mov     dword [pkt+4], 18
        mov     dword [pkt+8], 0
        mov     word [want], 9
        call    packet
        pop     di
        pop     es
        ret

read_capacity:
        push    cs
        pop     es
        mov     di, sense_buf
        mov     dword [pkt], 0x25
        mov     dword [pkt+4], 0
        mov     dword [pkt+8], 0
        mov     word [want], 4
        call    packet
        jc      .x
        mov     eax, [sense_buf]        ; last LBA, big-endian
        xchg    al, ah
        rol     eax, 16
        xchg    al, ah
        inc     eax
        mov     [capacity], eax
.x:     ret

; ------------------------------------------------------------------ data
s_pm:   db 'primary master', 0
s_ps:   db 'primary slave', 0
s_sm:   db 'secondary master', 0
s_ss:   db 'secondary slave', 0
msg_banner:  db ': stage 2', 13, 10, 'Looking for an ATAPI CD-ROM drive...', 13, 10, 0
msg_found:   db 'CD-ROM drive: ', 0
msg_colon:   db ', ', 0
msg_crlf:    db 13, 10, 0
msg_boot:    db 'Starting the CD boot image...', 13, 10, 0
msg_nodrive: db 'No ATAPI CD-ROM drive found.', 13, 10, 0
msg_nodisc:  db 'Cannot read the CD (no disc in the drive?).', 13, 10, 0
msg_notboot: db 'The CD is not bootable.', 13, 10, 0
msg_emul:    db 'This CD boots a floppy or hard disk image; only no-emulation CDs are supported.', 13, 10, 0
msg_hd:      db 'Press any key to boot from the hard disk.', 13, 10, 0
msg_hdfail:  db 'No bootable hard disk.', 0

align 4
old13:     dd 0
rd_lba:    dd 0
image_lba: dd 0
capacity:  dd 0
dap_ptr:   dw 0
dap_seg:   dw 0
io_base:   dw 0
io_ctrl:   dw 0
tmo:       dw 0
want:      dw 0
rd_cnt:    dw 0
blk_left:  dw 0
blk_done:  dw 0
load_seg:  dw 0
load_cnt:  dw 0
dev_sel:   db 0
tries:     db 0
boot_drv:  db 0
pkt:       times 12 db 0
sense_buf: times 18 db 0
res_end:

RES_KB equ (res_end - start + 1023) / 1024
