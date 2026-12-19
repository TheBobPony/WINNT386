; x87test.asm - Win32 console test bench: runs each test vector's instruction on the
; host FPU and through x87core, and writes both results to stdout.
; nasm -f bin -I<dir> -DVECTORS="vectors.bin" x87test.asm -o x87test.exe
;
; vector (256 bytes): +0 code[16] (instruction, NOPs, RET), +16 FNSAVE area[108],
;                     +124 mem[112], +236 eax
; result (456 bytes): +0 real area, +108 real mem, +220 real eax,
;                     +224 emu area, +332 emu mem, +444 emu eax, +448 status, +452 steps
BITS 32
IMAGEBASE equ 0x400000
VSZ equ 256
OSZ equ 456
MAXV equ 20000
VIRT equ 0x1000000                      ; virtual size of the one section

section hdr start=0 vstart=IMAGEBASE
mz:     db 'MZ'
        times 0x3C-2 db 0
        dd pe - IMAGEBASE
pe:     db 'PE', 0, 0
        dw 0x14C, 1
        dd 0, 0, 0
        dw opt_end - opt, 0x0103
opt:    dw 0x10B
        db 0, 0
        dd 0, 0, 0
        dd entry - IMAGEBASE
        dd 0x1000, 0
        dd IMAGEBASE
        dd 0x1000, 0x200
        dw 4, 0, 0, 0, 4, 0
        dd 0
        dd 0x1000 + VIRT
        dd 0x200
        dd 0
        dw 3, 0
        dd 0x100000, 0x1000, 0x100000, 0x1000
        dd 0, 16
        dd 0, 0
        dd imports - IMAGEBASE, imports_end - imports
        times 14 dd 0, 0
opt_end:
        db '.text', 0, 0, 0
        dd VIRT
        dd 0x1000
        dd text_raw_end - text_start
        dd 0x200
        dd 0, 0, 0
        dd 0xE0000060
        times 0x200 - ($ - $$) db 0

section text start=0x200 vstart=IMAGEBASE+0x1000
text_start:

entry:
        cld
        mov     esi, vectors
        mov     edi, outbuf
        mov     ecx, (vectors_end - vectors) / VSZ
.next:  push    ecx
        push    esi
        push    edi
        call    run_one
        pop     edi
        pop     esi
        pop     ecx
        add     esi, VSZ
        add     edi, OSZ
        loop    .next
        sub     edi, outbuf
        mov     [total], edi
        push    -11
        call    [GetStdHandle]
        push    0
        push    written
        push    dword [total]
        push    outbuf
        push    eax
        call    [WriteFile]
        push    0
        call    [ExitProcess]

run_one:                                ; esi = vector, edi = result
        mov     [cur_v], esi
        mov     [cur_o], edi
        ; ---- host FPU
        push    edi
        mov     edi, stub
        mov     ecx, 16
        rep movsb
        mov     esi, [cur_v]
        add     esi, 124
        mov     edi, mem_r
        mov     ecx, 112
        rep movsb
        pop     edi
        mov     esi, [cur_v]
        frstor  [esi+16]
        mov     eax, [esi+236]
        pushad
        mov     [save_esp], esp
        mov     esi, mem_r
        mov     edi, mem_r
        mov     ebx, mem_r
        call    stub
        mov     esp, [save_esp]
        mov     [eax_r], eax
        popad
        mov     edi, [cur_o]
        fnsave  [edi]
        mov     esi, mem_r
        lea     edi, [edi+108]
        mov     ecx, 112
        rep movsb
        mov     eax, [eax_r]
        mov     [edi], eax
        ; ---- emulator
        mov     esi, [cur_v]
        add     esi, 16
        mov     edi, [cur_o]
        add     edi, 224
        mov     ecx, 108 + 112
        rep movsb
        mov     ebx, [cur_o]
        sub     esp, XS_size
        mov     ebp, esp
        mov     edi, ebp
        xor     eax, eax
        mov     ecx, XS_size / 4
        rep stosd
        lea     eax, [ebx+224]
        mov     [ebp+XS.area], eax
        mov     esi, [cur_v]
        mov     eax, [esi+236]
        mov     [ebp+XS.regs], eax
        lea     eax, [ebx+332]
        mov     [ebp+XS.regs+3*4], eax
        mov     [ebp+XS.regs+6*4], eax
        mov     [ebp+XS.regs+7*4], eax
        mov     [ebp+XS.regs+4*4], esp
        mov     [ebp+XS.eip], esi
        mov     dword [ebp+XS.csel], 0x1B
        mov     dword [ebp+XS.dsel], 0x23
        mov     dword [ebp+XS.cbase], x87_base
        mov     dword [ebp+XS.count], 0
.step:  call    x87_step
        test    eax, eax
        jnz     .stop
        inc     dword [ebp+XS.count]
        cmp     dword [ebp+XS.count], 16
        jb      .step
.stop:  mov     ebx, [cur_o]
        mov     [ebx+448], eax
        mov     eax, [ebp+XS.count]
        mov     [ebx+452], eax
        mov     eax, [ebp+XS.regs]
        mov     [ebx+444], eax
        add     esp, XS_size
        ret

%include "x87core.asm"

align 4
imports:
        dd ilt - IMAGEBASE, 0, 0, k32name - IMAGEBASE, iat - IMAGEBASE
        dd 0, 0, 0, 0, 0
imports_end:
ilt:    dd hn1 - IMAGEBASE, hn2 - IMAGEBASE, hn3 - IMAGEBASE, 0
iat:
GetStdHandle: dd hn1 - IMAGEBASE
WriteFile:    dd hn2 - IMAGEBASE
ExitProcess:  dd hn3 - IMAGEBASE
        dd 0
hn1:    dw 0
        db 'GetStdHandle', 0
        align 2
hn2:    dw 0
        db 'WriteFile', 0
        align 2
hn3:    dw 0
        db 'ExitProcess', 0
k32name: db 'KERNEL32.dll', 0

align 16
stub:   times 16 db 0xC3
        db 0xC3
align 16
vectors:
        incbin VECTORS
vectors_end:
        times (0x200 - (($ - text_start) % 0x200)) % 0x200 db 0
text_raw_end:

absolute IMAGEBASE + 0x1000 + 0x600000       ; zero-filled part of the section
cur_v:  resd 1
cur_o:  resd 1
save_esp: resd 1
eax_r:  resd 1
total:  resd 1
written: resd 1
mem_r:  resb 112
outbuf: resb OSZ * MAXV
