; x87core.asm - software x87 FPU (387-class) for processors without a coprocessor.
;
; Position independent, no writable data of its own: all state is in an XS block that
; the caller provides (ebp points to it for every routine here). The x87 register file,
; control/status/tag words and instruction pointers live in a caller-supplied 108-byte
; area in FNSAVE (32-bit protected mode) format: ST(0)..ST(7) in stack order at +1Ch.
;
; Entry: x87_step - decode and execute one instruction at XS.eip.
;   returns eax = 0 executed (XS.eip advanced), 1 not an x87 instruction,
;                 2 unmasked exception pending (raise it), 3 invalid opcode,
;                 5 access violation (user address out of range)
;
; Arithmetic is done on unpacked numbers (UN): 64-bit significand plus 32 extra bits
; (with a sticky bit) and a 32-bit exponent, rounded once at the end with the
; control word's rounding and precision control, like the hardware.

IE equ 1
DE equ 2
ZE equ 4
OE equ 8
UE equ 16
PE equ 32
SF equ 64
CC0 equ 0x100
CC1 equ 0x200
CC2 equ 0x400
CC3 equ 0x4000
CCALL equ CC0|CC1|CC2|CC3

C_ZERO equ 0
C_FIN  equ 1
C_INF  equ 2
C_QNAN equ 3
C_SNAN equ 4
C_UNS  equ 5

struc UN
.g      resd 1
.lo     resd 1
.hi     resd 1
.exp    resd 1
.sign   resd 1
.cls    resd 1
.den    resd 1
.pad    resd 1
endstruc

struc XS
.area   resd 1
.regs   resd 8              ; EAX ECX EDX EBX ESP EBP ESI EDI
.eip    resd 1
.ip     resd 1
.user   resd 1
.fsbase resd 1
.gsbase resd 1
.csel   resd 1
.dsel   resd 1
.cbase  resd 1
.opsz   resd 1
.adsz   resd 1
.segb   resd 1
.op     resd 1
.modrm  resd 1
.ea     resd 1
.flags  resd 1
.c1     resd 1
.rc     resd 1
.pc     resd 1
.cw     resd 1
.emax   resd 1
.scale  resd 1
.nostore resd 1
.subflag resd 1
.cmode  resd 1
.stepsp resd 1
.ctrl   resd 1
.memop  resd 1
.cc     resd 1
.ccset  resd 1
.qlo    resd 1
.qhi    resd 1
.kq     resd 1
.p0     resd 1
.p1     resd 1
.p2     resd 1
.p3     resd 1
.q0     resd 1
.q1     resd 1
.q2     resd 1
.n      resd 6
.r      resd 4
.rt     resd 3
.sv_rc  resd 1
.sv_pc  resd 1
.sv_flags resd 1
.sv_cw  resd 1
.sv_cc  resd 1
.sv_ccset resd 1
.hcnt   resd 1
.hptr   resd 1
.hres   resd 1
.hz     resd 1
.kind   resd 1
.dsti   resd 1
.srcp   resd 1
.srcempty resd 1
.popn   resd 1
.tmp    resd 4
.ai     resd 1
.ldde   resd 1              ; a loaded memory operand was denormal
.tflags resd 1
.pad1   resd 1
.ua     resb 32
.ub     resb 32
.uc     resb 32
.t      resb 16*24
.mem    resb 112
.tf     resd 1              ; used by the kernel glue
.sehrec resd 1
.count  resd 1
.pad2   resd 1
endstruc

%define TP(n) ebp+XS.t+16*(n)

%macro LEAK 2               ; reg, label: address of a constant in this code
        mov     %1, [ebp+XS.cbase]
        add     %1, %2 - x87_base
%endmacro

%macro FOP 4                ; func, A temp, B temp, R temp
        lea     esi, [TP(%2)]
        lea     edi, [TP(%3)]
        lea     ebx, [TP(%4)]
        call    %1
%endmacro

%macro FOPK 4               ; func, A temp, B constant, R temp
        lea     esi, [TP(%2)]
        LEAK    edi, %3
        lea     ebx, [TP(%4)]
        call    %1
%endmacro

%macro FOPKA 4              ; func, A constant, B temp, R temp
        LEAK    esi, %2
        lea     edi, [TP(%3)]
        lea     ebx, [TP(%4)]
        call    %1
%endmacro

%macro TCOPY 2              ; dst temp, src temp
        lea     esi, [TP(%2)]
        lea     edi, [TP(%1)]
        call    copy10
%endmacro

%macro KCOPY 2              ; dst temp, constant
        LEAK    esi, %2
        lea     edi, [TP(%1)]
        call    copy10
%endmacro

x87_base:

; =========================================================================== decode
x87_step:
        mov     [ebp+XS.stepsp], esp
        cld
        xor     eax, eax
        mov     [ebp+XS.opsz], eax
        mov     [ebp+XS.adsz], eax
        mov     [ebp+XS.segb], eax
        mov     [ebp+XS.flags], eax
        mov     [ebp+XS.c1], eax
        mov     [ebp+XS.ctrl], eax
        mov     [ebp+XS.memop], eax
        mov     [ebp+XS.cc], eax
        mov     [ebp+XS.ccset], eax
        mov     [ebp+XS.nostore], eax
        mov     [ebp+XS.cmode], eax
        mov     [ebp+XS.ldde], eax
        mov     esi, [ebp+XS.eip]
        mov     ecx, 15
.pfx:
        call    fetchb
        cmp     al, 0x66
        jne     .p1
        mov     dword [ebp+XS.opsz], 1
        jmp     .pn
.p1:    cmp     al, 0x67
        jne     .p2
        mov     dword [ebp+XS.adsz], 1
        jmp     .pn
.p2:    cmp     al, 0x64
        jne     .p3
        mov     eax, [ebp+XS.fsbase]
        mov     [ebp+XS.segb], eax
        jmp     .pn
.p3:    cmp     al, 0x65
        jne     .p4
        mov     eax, [ebp+XS.gsbase]
        mov     [ebp+XS.segb], eax
        jmp     .pn
.p4:    cmp     al, 0x26
        je      .pz
        cmp     al, 0x2E
        je      .pz
        cmp     al, 0x36
        je      .pz
        cmp     al, 0x3E
        jne     .p5
.pz:    mov     dword [ebp+XS.segb], 0
        jmp     .pn
.p5:    cmp     al, 0xF2
        je      .pn
        cmp     al, 0xF3
        je      .pn
        cmp     al, 0x9B
        je      .wait
        cmp     al, 0xF0
        je      .lock
        cmp     al, 0xD8
        jb      .notfp
        cmp     al, 0xDF
        jbe     .esc
.notfp: mov     eax, 1
        ret
.lock:  mov     eax, 3
        ret
.pn:    dec     ecx
        jnz     .pfx
        jmp     .notfp
.wait:  cmp     ecx, 15                 ; WAIT on its own, not as a prefix
        jne     .notfp
        call    pending
        jnz     .pend
        mov     [ebp+XS.eip], esi
        xor     eax, eax
        ret
.pend:  mov     eax, 2
        ret
.esc:
        movzx   eax, al
        mov     [ebp+XS.op], eax
        call    fetchb
        movzx   eax, al
        mov     [ebp+XS.modrm], eax
        cmp     al, 0xC0
        jae     .reg
        call    calc_ea
        mov     dword [ebp+XS.memop], 1
.reg:
        mov     [ebp+XS.ip], esi
        mov     edi, [ebp+XS.area]
        movzx   eax, word [edi]
        mov     [ebp+XS.cw], eax
        mov     ecx, eax
        shr     ecx, 10
        and     ecx, 3
        mov     [ebp+XS.rc], ecx
        mov     ecx, eax
        shr     ecx, 8
        and     ecx, 3
        cmp     ecx, 1                  ; reserved precision setting: use 64 bits
        jne     .pcok
        mov     ecx, 3
.pcok:  mov     [ebp+XS.pc], ecx
        ; FNINIT, FNCLEX, FNSTENV, FNSTCW, FNSAVE, FNSTSW do not wait
        mov     eax, [ebp+XS.op]
        mov     ecx, [ebp+XS.modrm]
        cmp     ecx, 0xC0
        jae     .nwreg
        mov     edx, ecx
        shr     edx, 3
        and     edx, 7
        cmp     edx, 6
        jb      .waitck
        cmp     eax, 0xD9
        je      .nowait
        cmp     eax, 0xDD
        je      .nowait
        jmp     .waitck
.nwreg: cmp     eax, 0xDB
        jne     .nw2
        cmp     ecx, 0xE2
        je      .nowait
        cmp     ecx, 0xE3
        je      .nowait
        jmp     .waitck
.nw2:   cmp     eax, 0xDF
        jne     .waitck
        cmp     ecx, 0xE0
        je      .nowait
.waitck:
        call    pending
        jnz     .pend
.nowait:
        mov     eax, [ebp+XS.op]
        and     eax, 7
        shl     eax, 1
        cmp     dword [ebp+XS.modrm], 0xC0
        jb      .mem
        inc     eax
.mem:   mov     ebx, [ebp+XS.cbase]
        mov     eax, [ebx + eax*4 + (disp_tab - x87_base)]
        add     eax, ebx
        mov     ecx, [ebp+XS.modrm]
        shr     ecx, 3
        and     ecx, 7
        mov     edx, [ebp+XS.modrm]
        and     edx, 7
        call    eax
        test    eax, eax
        jnz     .ret
        call    finish_instr
        mov     eax, [ebp+XS.ip]
        mov     [ebp+XS.eip], eax
        xor     eax, eax
.ret:   ret

disp_tab:
        dd      h_d8m - x87_base, h_d8r - x87_base, h_d9m - x87_base, h_d9r - x87_base
        dd      h_dam - x87_base, h_dar - x87_base, h_dbm - x87_base, h_dbr - x87_base
        dd      h_dcm - x87_base, h_dcr - x87_base, h_ddm - x87_base, h_ddr - x87_base
        dd      h_dem - x87_base, h_der - x87_base, h_dfm - x87_base, h_dfr - x87_base

; pending: ZF=0 if an unmasked exception is pending
pending:
        mov     edi, [ebp+XS.area]
        mov     eax, [edi]
        not     eax
        and     eax, [edi+4]
        and     eax, 0x3F
        ret

finish_instr:
        mov     edi, [ebp+XS.area]
        test    dword [ebp+XS.flags], DE
        jz      .de
        test    word [edi], DE
        jnz     .de
        and     dword [ebp+XS.flags], IE|DE|SF ; unmasked denormal: stop before the operation
.de:
        movzx   eax, word [edi+4]
        or      eax, [ebp+XS.flags]
        mov     ecx, [ebp+XS.ccset]
        not     ecx
        and     eax, ecx
        or      eax, [ebp+XS.cc]
        movzx   ecx, word [edi]
        not     ecx
        and     ecx, eax
        and     ecx, 0x3F
        jz      .noes
        or      eax, 0x8080
        jmp     .sw
.noes:  and     eax, 0x7F7F
.sw:    mov     [edi+4], ax
        cmp     dword [ebp+XS.ctrl], 0
        jne     .done
        mov     eax, [ebp+XS.eip]
        mov     [edi+0x0C], eax
        mov     eax, [ebp+XS.op]
        and     eax, 7
        shl     eax, 8
        or      eax, [ebp+XS.modrm]
        shl     eax, 16
        mov     ax, [ebp+XS.csel]
        mov     [edi+0x10], eax
        cmp     dword [ebp+XS.memop], 0
        je      .done
        mov     eax, [ebp+XS.ea]
        mov     [edi+0x14], eax
        mov     eax, [ebp+XS.dsel]
        mov     [edi+0x18], ax
.done:  ret

; --------------------------------------------------------------------------- fetch/memory
fetchb:
        cmp     dword [ebp+XS.user], 0
        je      .ok
        cmp     esi, 0x7FFF0000
        jae     av_exit
.ok:    mov     al, [esi]
        inc     esi
        ret

fetchw:
        cmp     dword [ebp+XS.user], 0
        je      .ok
        cmp     esi, 0x7FFF0000-2
        jae     av_exit
.ok:    movzx   eax, word [esi]
        add     esi, 2
        ret

fetchd:
        cmp     dword [ebp+XS.user], 0
        je      .ok
        cmp     esi, 0x7FFF0000-4
        jae     av_exit
.ok:    mov     eax, [esi]
        add     esi, 4
        ret

chk_ea:                                 ; ecx = length
        cmp     dword [ebp+XS.user], 0
        je      .ok
        mov     eax, [ebp+XS.ea]
        add     eax, ecx
        jc      av_exit
        cmp     eax, 0x7FFF0000
        ja      av_exit
.ok:    ret

rdmem:                                  ; ecx = length: [ea] -> XS.mem
        call    chk_ea
        push    esi
        push    edi
        mov     esi, [ebp+XS.ea]
        lea     edi, [ebp+XS.mem]
        rep movsb
        pop     edi
        pop     esi
        ret

wrmem:                                  ; ecx = length: XS.mem -> [ea]
        call    chk_ea
        push    esi
        push    edi
        lea     esi, [ebp+XS.mem]
        mov     edi, [ebp+XS.ea]
        rep movsb
        pop     edi
        pop     esi
        ret

av_exit:
        mov     esp, [ebp+XS.stepsp]
        mov     eax, 5
        ret

calc_ea:                                ; esi -> byte after ModRM
        mov     eax, [ebp+XS.modrm]
        mov     edx, eax
        shr     edx, 6
        and     eax, 7
        cmp     dword [ebp+XS.adsz], 0
        jne     .a16
        xor     ebx, ebx
        cmp     eax, 4
        jne     .nosib
        call    fetchb
        movzx   eax, al
        mov     ecx, eax
        shr     ecx, 6
        push    eax
        shr     eax, 3
        and     eax, 7
        cmp     eax, 4
        je      .noidx
        mov     eax, [ebp+XS.regs+eax*4]
        shl     eax, cl
        add     ebx, eax
.noidx: pop     eax
        and     eax, 7
        cmp     eax, 5
        jne     .base
        test    edx, edx
        jnz     .base
        call    fetchd
        add     ebx, eax
        jmp     .disp
.base:  add     ebx, [ebp+XS.regs+eax*4]
        jmp     .disp
.nosib: cmp     eax, 5
        jne     .rmreg
        test    edx, edx
        jnz     .rmreg
        call    fetchd
        add     ebx, eax
        jmp     .disp
.rmreg: add     ebx, [ebp+XS.regs+eax*4]
.disp:  cmp     edx, 1
        jne     .d32
        call    fetchb
        movsx   eax, al
        add     ebx, eax
        jmp     .done
.d32:   cmp     edx, 2
        jne     .done
        call    fetchd
        add     ebx, eax
.done:  add     ebx, [ebp+XS.segb]
        mov     [ebp+XS.ea], ebx
        ret
.a16:                                   ; 16-bit addressing
        xor     ebx, ebx
        test    edx, edx
        jnz     .r16
        cmp     eax, 6
        jne     .r16
        call    fetchw
        mov     ebx, eax
        jmp     .f16
.r16:   cmp     eax, 4
        jae     .one
        test    eax, 2                  ; 0,1: BX  2,3: BP
        jz      .bx
        add     ebx, [ebp+XS.regs+5*4]
        jmp     .ix
.bx:    add     ebx, [ebp+XS.regs+3*4]
.ix:    test    eax, 1                  ; even: SI  odd: DI
        jz      .si
        add     ebx, [ebp+XS.regs+7*4]
        jmp     .d16
.si:    add     ebx, [ebp+XS.regs+6*4]
        jmp     .d16
.one:   cmp     eax, 4
        jne     .o5
        add     ebx, [ebp+XS.regs+6*4]
        jmp     .d16
.o5:    cmp     eax, 5
        jne     .o6
        add     ebx, [ebp+XS.regs+7*4]
        jmp     .d16
.o6:    cmp     eax, 6
        jne     .o7
        add     ebx, [ebp+XS.regs+5*4]
        jmp     .d16
.o7:    add     ebx, [ebp+XS.regs+3*4]
.d16:   cmp     edx, 1
        jne     .w16
        call    fetchb
        movsx   eax, al
        add     ebx, eax
        jmp     .f16
.w16:   cmp     edx, 2
        jne     .f16
        call    fetchw
        add     ebx, eax
.f16:   and     ebx, 0xFFFF
        jmp     .done

; =========================================================================== register stack
get_top:
        mov     eax, [ebp+XS.area]
        movzx   eax, word [eax+4]
        shr     eax, 11
        and     eax, 7
        ret

st_ptr:                                 ; ecx = i -> eax = address of ST(i)
        lea     eax, [ecx+ecx*4]
        shl     eax, 1
        add     eax, [ebp+XS.area]
        add     eax, 0x1C
        ret

st_tag:                                 ; ecx = i -> eax = tag (3 = empty)
        push    ecx
        call    get_top
        add     ecx, eax
        and     ecx, 7
        shl     ecx, 1
        mov     eax, [ebp+XS.area]
        movzx   eax, word [eax+8]
        shr     eax, cl
        and     eax, 3
        pop     ecx
        ret

set_tag:                                ; ecx = i, edx = tag (edx clobbered)
        push    ecx
        push    ebx
        call    get_top
        add     ecx, eax
        and     ecx, 7
        shl     ecx, 1
        mov     ebx, [ebp+XS.area]
        mov     eax, 3
        shl     eax, cl
        not     eax
        and     [ebx+8], ax
        shl     edx, cl
        or      [ebx+8], dx
        pop     ebx
        pop     ecx
        ret

tag_val:                                ; esi = extended value -> edx = tag
        movzx   eax, word [esi+8]
        and     eax, 0x7FFF
        jnz     .nz
        mov     edx, [esi]
        or      edx, [esi+4]
        jnz     .sp
        mov     edx, 1
        ret
.nz:    cmp     eax, 0x7FFF
        je      .sp
        test    dword [esi+4], 0x80000000
        jz      .sp
        xor     edx, edx
        ret
.sp:    mov     edx, 2
        ret

write_st:                               ; ecx = i, esi = value
        push    edi
        call    st_ptr
        mov     edi, eax
        call    copy10
        call    tag_val
        call    set_tag
        pop     edi
        ret

copy10:                                 ; [esi] -> [edi], 10 bytes
        mov     eax, [esi]
        mov     [edi], eax
        mov     eax, [esi+4]
        mov     [edi+4], eax
        mov     ax, [esi+8]
        mov     [edi+8], ax
        ret

st_indef:                               ; ebx = destination
        mov     dword [ebx], 0
        mov     dword [ebx+4], 0xC0000000
        mov     word [ebx+8], 0xFFFF
        ret

push_slots:                             ; ST(i+1) = ST(i), ST(0) = old ST(7), TOP--
        push    esi
        push    edi
        mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        push    dword [esi+70]
        push    dword [esi+74]
        push    dword [esi+78]
        std
        lea     edi, [esi+79]
        add     esi, 69
        mov     ecx, 70
        rep movsb
        cld
        mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        pop     eax
        mov     [esi+8], ax
        pop     dword [esi+4]
        pop     dword [esi]
        mov     esi, [ebp+XS.area]
        mov     ax, [esi+4]
        mov     cx, ax
        sub     cx, 0x800
        and     cx, 0x3800
        and     ax, 0xC7FF
        or      ax, cx
        mov     [esi+4], ax
        pop     edi
        pop     esi
        ret

pop_slots:                              ; ST(i) = ST(i+1), ST(7) = old ST(0), TOP++
        push    esi
        push    edi
        mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        push    dword [esi]
        push    dword [esi+4]
        push    dword [esi+8]
        mov     edi, esi
        add     esi, 10
        mov     ecx, 70
        rep movsb
        pop     eax
        mov     [edi+8], ax
        pop     dword [edi+4]
        pop     dword [edi]
        mov     esi, [ebp+XS.area]
        mov     ax, [esi+4]
        mov     cx, ax
        add     cx, 0x800
        and     cx, 0x3800
        and     ax, 0xC7FF
        or      ax, cx
        mov     [esi+4], ax
        pop     edi
        pop     esi
        ret

fpush:                                  ; esi = value (not inside the register area)
        push    esi                     ; CF=1 if not pushed
        mov     ecx, 7
        call    st_tag
        cmp     eax, 3
        je      .ok
        mov     eax, 1
        call    stk_fault
        jz      .abort
        pop     esi
        lea     esi, [TP(23)]
        push    esi
        mov     ebx, esi
        call    st_indef
.ok:    call    push_slots
        pop     esi
        xor     ecx, ecx
        call    write_st
        clc
        ret
.abort: pop     esi
        stc
        ret

fpop:
        xor     ecx, ecx
        mov     edx, 3
        call    set_tag
        jmp     pop_slots

; stk_fault: eax = 1 overflow / 0 underflow. Returns ZF=1 if invalid is unmasked.
stk_fault:
        or      dword [ebp+XS.flags], IE|SF
        or      dword [ebp+XS.ccset], CC1
        and     dword [ebp+XS.cc], ~CC1
        test    eax, eax
        jz      .u
        or      dword [ebp+XS.cc], CC1
.u:     test    dword [ebp+XS.cw], IE
        ret

; unm: ZF=0 if the result must not be stored (unmasked I/D/Z, or a store refused)
unm:
        mov     eax, [ebp+XS.cw]
        not     eax
        and     eax, [ebp+XS.flags]
        and     eax, IE|DE|ZE
        or      eax, [ebp+XS.nostore]
        ret

cc_arith:                               ; C1 = rounded up
        or      dword [ebp+XS.ccset], CC1
        and     dword [ebp+XS.cc], ~CC1
        test    dword [ebp+XS.flags], PE
        jz      .r
        cmp     dword [ebp+XS.c1], 0
        je      .r
        or      dword [ebp+XS.cc], CC1
.r:     ret

clr_c1:
        or      dword [ebp+XS.ccset], CC1
        and     dword [ebp+XS.cc], ~CC1
        ret

; need_st0: CF=1 if ST(0) is empty (stack fault handled, indefinite stored if masked)
need_st0:
        xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        jne     .ok
        xor     eax, eax
        call    stk_fault
        jz      .x
        lea     ebx, [TP(21)]
        call    st_indef
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
.x:     stc
        ret
.ok:    clc
        ret

; need_st01: CF=1 if ST(0) or ST(1) is empty; ecx = register to get the indefinite
need_st01:
        push    ecx
        xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        je      .e
        mov     ecx, 1
        call    st_tag
        cmp     eax, 3
        je      .e
        pop     ecx
        clc
        ret
.e:     xor     eax, eax
        call    stk_fault
        jz      .x
        lea     ebx, [TP(21)]
        call    st_indef
        pop     ecx
        push    ecx
        lea     esi, [TP(21)]
        call    write_st
        pop     ecx
        stc
        ret
.x:     pop     ecx
        stc
        ret

; =========================================================================== unpacked numbers
unpack:                                 ; esi = extended -> edi = UN (esi, ebx preserved)
        mov     eax, [esi]
        mov     edx, [esi+4]
        movzx   ecx, word [esi+8]
        mov     dword [edi+UN.g], 0
        mov     [edi+UN.lo], eax
        mov     [edi+UN.hi], edx
        mov     dword [edi+UN.den], 0
        push    ecx
        shr     ecx, 15
        mov     [edi+UN.sign], ecx
        pop     ecx
        and     ecx, 0x7FFF
        jz      .ezero
        mov     [edi+UN.exp], ecx
        cmp     ecx, 0x7FFF
        je      .emax
        test    edx, edx
        jns     .uns
        mov     dword [edi+UN.cls], C_FIN
        ret
.ezero: mov     ecx, eax
        or      ecx, edx
        jnz     .den
        mov     dword [edi+UN.exp], 0
        mov     dword [edi+UN.cls], C_ZERO
        ret
.den:   mov     dword [edi+UN.den], 1
        mov     dword [edi+UN.exp], 1
        mov     dword [edi+UN.cls], C_FIN
        jmp     norm_un
.emax:  test    edx, edx
        jns     .uns
        mov     ecx, edx
        and     ecx, 0x7FFFFFFF
        or      ecx, eax
        jz      .inf
        test    edx, 0x40000000
        jz      .snan
        mov     dword [edi+UN.cls], C_QNAN
        ret
.snan:  mov     dword [edi+UN.cls], C_SNAN
        ret
.inf:   mov     dword [edi+UN.cls], C_INF
        ret
.uns:   mov     dword [edi+UN.cls], C_UNS
        ret

norm_un:                                ; edi = UN with a nonzero significand
        mov     eax, [edi+UN.hi]
        or      eax, [edi+UN.lo]
        or      eax, [edi+UN.g]
        jz      .done
.w:     mov     edx, [edi+UN.hi]
        test    edx, edx
        jnz     .bits
        mov     eax, [edi+UN.lo]
        mov     [edi+UN.hi], eax
        mov     eax, [edi+UN.g]
        mov     [edi+UN.lo], eax
        mov     dword [edi+UN.g], 0
        sub     dword [edi+UN.exp], 32
        jmp     .w
.bits:  bsr     ecx, edx
        neg     ecx
        add     ecx, 31
        jz      .done
        mov     eax, [edi+UN.lo]
        shld    edx, eax, cl
        mov     [edi+UN.hi], edx
        mov     edx, [edi+UN.g]
        shld    eax, edx, cl
        mov     [edi+UN.lo], eax
        shl     edx, cl
        mov     [edi+UN.g], edx
        sub     [edi+UN.exp], ecx
.done:  ret

shr_un:                                 ; edi = UN, ecx = count; sticky into g bit 0
        test    ecx, ecx
        jz      .ret
        push    ebx
        cmp     ecx, 96
        jb      .lt
        mov     eax, [edi+UN.hi]
        or      eax, [edi+UN.lo]
        or      eax, [edi+UN.g]
        neg     eax
        sbb     eax, eax
        and     eax, 1
        mov     [edi+UN.g], eax
        mov     dword [edi+UN.lo], 0
        mov     dword [edi+UN.hi], 0
        pop     ebx
        ret
.lt:    xor     ebx, ebx
.w:     cmp     ecx, 32
        jb      .b
        or      ebx, [edi+UN.g]
        mov     eax, [edi+UN.lo]
        mov     [edi+UN.g], eax
        mov     eax, [edi+UN.hi]
        mov     [edi+UN.lo], eax
        mov     dword [edi+UN.hi], 0
        sub     ecx, 32
        jmp     .w
.b:     test    ecx, ecx
        jz      .fin
        mov     eax, [edi+UN.g]
        mov     edx, 1
        shl     edx, cl
        dec     edx
        and     edx, eax
        or      ebx, edx
        mov     edx, [edi+UN.lo]
        shrd    eax, edx, cl
        mov     [edi+UN.g], eax
        mov     eax, [edi+UN.hi]
        shrd    edx, eax, cl
        mov     [edi+UN.lo], edx
        shr     eax, cl
        mov     [edi+UN.hi], eax
.fin:   neg     ebx
        sbb     ebx, ebx
        and     ebx, 1
        or      [edi+UN.g], ebx
        pop     ebx
.ret:   ret

; do_round: round edi = UN at the XS.pc position with XS.rc. eax = 1 if inexact.
do_round:
        push    ebx
        mov     ecx, [ebp+XS.pc]
        cmp     ecx, 0
        je      .p24
        cmp     ecx, 2
        je      .p53
        mov     eax, [edi+UN.g]
        mov     edx, eax
        and     edx, 0x7FFFFFFF
        shr     eax, 31
        mov     ecx, [edi+UN.lo]
        and     ecx, 1
        jmp     .decide
.p53:   mov     eax, [edi+UN.lo]
        mov     edx, eax
        and     edx, 0x3FF
        or      edx, [edi+UN.g]
        mov     ecx, eax
        shr     eax, 10
        and     eax, 1
        shr     ecx, 11
        and     ecx, 1
        jmp     .decide
.p24:   mov     eax, [edi+UN.hi]
        mov     edx, eax
        and     edx, 0x7F
        or      edx, [edi+UN.lo]
        or      edx, [edi+UN.g]
        mov     ecx, eax
        shr     eax, 7
        and     eax, 1
        shr     ecx, 8
        and     ecx, 1
.decide:
        mov     ebx, eax
        or      ebx, edx
        jz      .exact
        or      dword [ebp+XS.flags], PE
        mov     ebx, [ebp+XS.rc]
        test    ebx, ebx
        jnz     .notnear
        test    eax, eax
        jz      .noinc
        test    edx, edx
        jnz     .inc
        test    ecx, ecx
        jnz     .inc
        jmp     .noinc
.notnear:
        cmp     ebx, 3
        je      .noinc
        mov     edx, [edi+UN.sign]
        cmp     ebx, 1
        je      .down
        test    edx, edx
        jz      .inc
        jmp     .noinc
.down:  test    edx, edx
        jnz     .inc
.noinc: call    .clear
        mov     eax, 1
        pop     ebx
        ret
.inc:   call    .clear
        mov     dword [ebp+XS.c1], 1
        mov     ecx, [ebp+XS.pc]
        cmp     ecx, 0
        je      .i24
        cmp     ecx, 2
        je      .i53
        add     dword [edi+UN.lo], 1
        adc     dword [edi+UN.hi], 0
        jmp     .ic
.i53:   add     dword [edi+UN.lo], 0x800
        adc     dword [edi+UN.hi], 0
        jmp     .ic
.i24:   add     dword [edi+UN.hi], 0x100
.ic:    jnc     .ok
        mov     dword [edi+UN.hi], 0x80000000
        inc     dword [edi+UN.exp]
.ok:    mov     eax, 1
        pop     ebx
        ret
.exact: xor     eax, eax
        pop     ebx
        ret
.clear: mov     dword [edi+UN.g], 0
        mov     ecx, [ebp+XS.pc]
        cmp     ecx, 0
        je      .c24
        cmp     ecx, 2
        jne     .cr
        and     dword [edi+UN.lo], 0xFFFFF800
        ret
.c24:   and     dword [edi+UN.hi], 0xFFFFFF00
        mov     dword [edi+UN.lo], 0
.cr:    ret

; round_core: edi = UN (finite, nonzero, normalized), exponent biased for the target.
; XS.emax = largest finite exponent, XS.scale = 1 to rescale on unmasked O/U (registers),
; 0 to refuse the store (memory). Leaves exp = 0 for a denormal, emax+1 for infinity.
round_core:
        mov     dword [ebp+XS.c1], 0
        mov     eax, [edi+UN.exp]
        cmp     eax, 0
        jg      .normal
        test    dword [ebp+XS.cw], UE
        jnz     .mu
        or      dword [ebp+XS.flags], UE
        cmp     dword [ebp+XS.scale], 0
        je      .nost
        add     dword [edi+UN.exp], 24576
        jmp     .normal
.nost:  mov     dword [ebp+XS.nostore], 1
        ret
.mu:    mov     ecx, 1
        sub     ecx, eax
        call    shr_un
        mov     dword [edi+UN.exp], 1
        call    do_round
        test    eax, eax
        jz      .mu2
        or      dword [ebp+XS.flags], UE
.mu2:   mov     eax, [edi+UN.hi]
        test    eax, eax
        js      .ret
        mov     dword [edi+UN.exp], 0
        or      eax, [edi+UN.lo]
        jnz     .ret
        mov     dword [edi+UN.cls], C_ZERO
.ret:   ret
.normal:
        call    do_round
        mov     eax, [edi+UN.exp]
        cmp     eax, [ebp+XS.emax]
        jg      .ovf
        ret
.ovf:   test    dword [ebp+XS.cw], OE
        jnz     .mo
        or      dword [ebp+XS.flags], OE
        cmp     dword [ebp+XS.scale], 0
        jne     .oresc
        and     dword [ebp+XS.flags], ~PE
        jmp     .nost
.oresc: sub     dword [edi+UN.exp], 24576
        ret
.mo:    or      dword [ebp+XS.flags], OE|PE
        mov     ecx, [ebp+XS.rc]
        mov     edx, [edi+UN.sign]
        test    ecx, ecx
        jz      .toinf
        cmp     ecx, 3
        je      .tomax
        cmp     ecx, 1
        jne     .rup
        test    edx, edx
        jnz     .toinf
        jmp     .tomax
.rup:   test    edx, edx
        jz      .toinf
.tomax: mov     eax, [ebp+XS.emax]
        mov     [edi+UN.exp], eax
        mov     dword [edi+UN.hi], 0xFFFFFFFF
        mov     dword [edi+UN.lo], 0xFFFFFFFF
        mov     dword [edi+UN.g], 0
        mov     ecx, [ebp+XS.pc]
        test    ecx, ecx
        jnz     .tm53
        mov     dword [edi+UN.hi], 0xFFFFFF00
        mov     dword [edi+UN.lo], 0
        jmp     .tmc
.tm53:  cmp     ecx, 2
        jne     .tmc
        mov     dword [edi+UN.lo], 0xFFFFF800
.tmc:   mov     dword [ebp+XS.c1], 0
        ret
.toinf: mov     eax, [ebp+XS.emax]
        inc     eax
        mov     [edi+UN.exp], eax
        mov     dword [edi+UN.hi], 0x80000000
        mov     dword [edi+UN.lo], 0
        mov     dword [edi+UN.cls], C_INF
        mov     dword [ebp+XS.c1], 1
        ret

pack80:                                 ; edi = UN -> ebx = extended
        mov     eax, [edi+UN.lo]
        mov     [ebx], eax
        mov     eax, [edi+UN.hi]
        mov     [ebx+4], eax
        mov     eax, [edi+UN.exp]
        and     eax, 0x7FFF
        mov     ecx, [edi+UN.sign]
        shl     ecx, 15
        or      eax, ecx
        mov     [ebx+8], ax
        ret

; finish_ext: edi = UN result -> ebx = extended, rounded with XS.pc/XS.rc
finish_ext:
        mov     eax, [edi+UN.cls]
        cmp     eax, C_FIN
        jne     .spec
        mov     dword [ebp+XS.emax], 0x7FFE
        mov     dword [ebp+XS.scale], 1
        push    ebx
        call    round_core
        pop     ebx
        mov     eax, [edi+UN.cls]
        cmp     eax, C_FIN
        je      pack80
.spec:  cmp     eax, C_ZERO
        jne     .ni
        xor     eax, eax
        mov     [edi+UN.exp], eax
        mov     [edi+UN.hi], eax
        mov     [edi+UN.lo], eax
        jmp     pack80
.ni:    cmp     eax, C_INF
        jne     pack80
        mov     dword [edi+UN.exp], 0x7FFF
        mov     dword [edi+UN.hi], 0x80000000
        mov     dword [edi+UN.lo], 0
        jmp     pack80

; finish64: like finish_ext but at 64-bit precision regardless of the control word
finish64:
        push    dword [ebp+XS.pc]
        mov     dword [ebp+XS.pc], 3
        call    finish_ext
        pop     dword [ebp+XS.pc]
        ret

; --------------------------------------------------------------------------- NaN rules
nan2:                                   ; esi = UN a, edi = UN b (one is a NaN) -> ebx
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_SNAN
        je      .ie
        cmp     edx, C_SNAN
        jne     .noie
.ie:    or      dword [ebp+XS.flags], IE
.noie:  cmp     eax, C_QNAN
        jb      .useb
        cmp     edx, C_QNAN
        jb      .usea
        cmp     eax, edx
        je      .larger
        cmp     eax, C_QNAN
        je      .usea
        jmp     .useb
.larger:
        mov     ecx, [esi+UN.hi]
        and     ecx, 0x3FFFFFFF
        mov     eax, [edi+UN.hi]
        and     eax, 0x3FFFFFFF
        cmp     ecx, eax
        ja      .usea
        jb      .useb
        mov     ecx, [esi+UN.lo]
        cmp     ecx, [edi+UN.lo]
        ja      .usea
        jb      .useb
        mov     ecx, [esi+UN.sign]      ; same significand: the positive one
        cmp     ecx, [edi+UN.sign]
        jbe     .usea
        jmp     .useb
.usea:  mov     edi, esi
.useb:  or      dword [edi+UN.hi], 0x40000000
        jmp     pack80

special2:                               ; esi, edi = UN a, b; CF=1 if result written to ebx
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_UNS
        je      .ind
        cmp     edx, C_UNS
        je      .ind
        cmp     eax, C_QNAN
        jae     .nan
        cmp     edx, C_QNAN
        jae     .nan
        mov     eax, [esi+UN.den]
        or      eax, [edi+UN.den]
        or      eax, [ebp+XS.ldde]
        jz      .r
        or      dword [ebp+XS.flags], DE
.r:     clc
        ret
.ind:   or      dword [ebp+XS.flags], IE
        call    st_indef
        stc
        ret
.nan:   call    nan2
        stc
        ret

special1:                               ; esi = UN; CF=1 if result written to ebx
        mov     eax, [esi+UN.cls]
        cmp     eax, C_UNS
        je      .ind
        cmp     eax, C_QNAN
        jb      .ok
        jne     .s
        jmp     .q
.s:     or      dword [ebp+XS.flags], IE
.q:     mov     edi, esi
        or      dword [edi+UN.hi], 0x40000000
        call    pack80
        stc
        ret
.ok:    cmp     dword [esi+UN.den], 0
        je      .r
        or      dword [ebp+XS.flags], DE
.r:     clc
        ret
.ind:   or      dword [ebp+XS.flags], IE
        call    st_indef
        stc
        ret

binop_unpack:                           ; esi, edi = extended a, b -> esi = ua, edi = ub
        push    edi
        lea     edi, [ebp+XS.ua]
        call    unpack
        pop     esi
        lea     edi, [ebp+XS.ub]
        call    unpack
        lea     esi, [ebp+XS.ua]
        lea     edi, [ebp+XS.ub]
        ret

; =========================================================================== core arithmetic
add_core:                               ; esi, edi finite nonzero -> esi = result (unrounded)
        mov     eax, [esi+UN.exp]
        cmp     eax, [edi+UN.exp]
        jge     .ok
        xchg    esi, edi
.ok:    mov     ecx, [esi+UN.exp]
        sub     ecx, [edi+UN.exp]
        call    shr_un
        mov     eax, [esi+UN.sign]
        cmp     eax, [edi+UN.sign]
        jne     .sub
        mov     eax, [edi+UN.g]
        add     [esi+UN.g], eax
        mov     eax, [edi+UN.lo]
        adc     [esi+UN.lo], eax
        mov     eax, [edi+UN.hi]
        adc     [esi+UN.hi], eax
        jnc     .done
        push    edi
        mov     edi, esi
        mov     ecx, 1
        call    shr_un
        pop     edi
        or      dword [esi+UN.hi], 0x80000000
        inc     dword [esi+UN.exp]
.done:  ret
.sub:   mov     eax, [esi+UN.hi]
        cmp     eax, [edi+UN.hi]
        ja      .ageb
        jb      .bgt
        mov     eax, [esi+UN.lo]
        cmp     eax, [edi+UN.lo]
        ja      .ageb
        jb      .bgt
        mov     eax, [esi+UN.g]
        cmp     eax, [edi+UN.g]
        jae     .ageb
.bgt:   xchg    esi, edi
.ageb:  mov     eax, [edi+UN.g]
        sub     [esi+UN.g], eax
        mov     eax, [edi+UN.lo]
        sbb     [esi+UN.lo], eax
        mov     eax, [edi+UN.hi]
        sbb     [esi+UN.hi], eax
        mov     eax, [esi+UN.hi]
        or      eax, [esi+UN.lo]
        or      eax, [esi+UN.g]
        jz      .zero
        push    edi
        mov     edi, esi
        call    norm_un
        pop     edi
        ret
.zero:  mov     dword [esi+UN.cls], C_ZERO
        xor     eax, eax
        cmp     dword [ebp+XS.rc], 1
        sete    al
        mov     [esi+UN.sign], eax
        ret

mul_core:                               ; esi *= edi (finite nonzero)
        mov     eax, [esi+UN.exp]
        add     eax, [edi+UN.exp]
        sub     eax, 16383
        mov     [esi+UN.exp], eax
        mov     eax, [esi+UN.lo]
        mul     dword [edi+UN.lo]
        mov     [ebp+XS.p0], eax
        mov     [ebp+XS.p1], edx
        mov     eax, [esi+UN.hi]
        mul     dword [edi+UN.hi]
        mov     [ebp+XS.p2], eax
        mov     [ebp+XS.p3], edx
        mov     eax, [esi+UN.lo]
        mul     dword [edi+UN.hi]
        add     [ebp+XS.p1], eax
        adc     [ebp+XS.p2], edx
        adc     dword [ebp+XS.p3], 0
        mov     eax, [esi+UN.hi]
        mul     dword [edi+UN.lo]
        add     [ebp+XS.p1], eax
        adc     [ebp+XS.p2], edx
        adc     dword [ebp+XS.p3], 0
        mov     eax, [ebp+XS.p3]
        test    eax, eax
        js      .top
        mov     edx, [ebp+XS.p2]
        shld    eax, edx, 1
        mov     [esi+UN.hi], eax
        mov     eax, [ebp+XS.p1]
        shld    edx, eax, 1
        mov     [esi+UN.lo], edx
        mov     edx, [ebp+XS.p0]
        shld    eax, edx, 1
        shl     edx, 1
        jmp     .st
.top:   inc     dword [esi+UN.exp]
        mov     [esi+UN.hi], eax
        mov     eax, [ebp+XS.p2]
        mov     [esi+UN.lo], eax
        mov     eax, [ebp+XS.p1]
        mov     edx, [ebp+XS.p0]
.st:    test    edx, edx
        jz      .s0
        or      eax, 1
.s0:    mov     [esi+UN.g], eax
        ret

div_core:                               ; esi /= edi (finite nonzero)
        mov     eax, [esi+UN.exp]
        sub     eax, [edi+UN.exp]
        add     eax, 16383
        mov     [esi+UN.exp], eax
        push    ebx
        push    esi
        mov     eax, [esi+UN.lo]
        mov     edx, [esi+UN.hi]
        xor     ecx, ecx
        cmp     edx, [edi+UN.hi]
        ja      .go
        jb      .sh
        cmp     eax, [edi+UN.lo]
        jae     .go
.sh:    shl     eax, 1
        rcl     edx, 1
        rcl     ecx, 1
        dec     dword [esi+UN.exp]
.go:    xor     ebx, ebx
        mov     [ebp+XS.q0], ebx
        mov     [ebp+XS.q1], ebx
        mov     [ebp+XS.q2], ebx
        mov     ebx, 96
        mov     esi, [edi+UN.lo]
.loop:  test    ecx, ecx
        jnz     .sub
        cmp     edx, [edi+UN.hi]
        ja      .sub
        jb      .nos
        cmp     eax, esi
        jb      .nos
.sub:   sub     eax, esi
        sbb     edx, [edi+UN.hi]
        sbb     ecx, 0
        stc
        jmp     .shq
.nos:   clc
.shq:   rcl     dword [ebp+XS.q0], 1
        rcl     dword [ebp+XS.q1], 1
        rcl     dword [ebp+XS.q2], 1
        shl     eax, 1
        rcl     edx, 1
        rcl     ecx, 1
        dec     ebx
        jnz     .loop
        pop     esi
        or      eax, edx
        or      eax, ecx
        mov     eax, [ebp+XS.q0]
        jz      .ns
        or      eax, 1
.ns:    mov     [esi+UN.g], eax
        mov     eax, [ebp+XS.q1]
        mov     [esi+UN.lo], eax
        mov     eax, [ebp+XS.q2]
        mov     [esi+UN.hi], eax
        pop     ebx
        ret

sqrt_core:                              ; esi = sqrt(esi) (finite, positive)
        push    ebx
        push    esi
        xor     eax, eax
        lea     edi, [ebp+XS.n]
        mov     ecx, 6+4+3
        rep stosd
        mov     eax, [esi+UN.exp]
        sub     eax, 16383
        mov     edx, [esi+UN.hi]
        mov     ecx, [esi+UN.lo]
        test    eax, 1
        jz      .even
        mov     [ebp+XS.n+20], edx      ; odd exponent: N = m << 128
        mov     [ebp+XS.n+16], ecx
        dec     eax
        jmp     .go
.even:  mov     ebx, ecx                ; even: N = m << 127
        shl     ebx, 31
        mov     [ebp+XS.n+12], ebx
        shrd    ecx, edx, 1
        mov     [ebp+XS.n+16], ecx
        shr     edx, 1
        mov     [ebp+XS.n+20], edx
.go:    sar     eax, 1
        add     eax, 16383
        mov     [esi+UN.exp], eax
        mov     ecx, 96
.loop:  push    ecx
%rep 2
        shl     dword [ebp+XS.n], 1
        rcl     dword [ebp+XS.n+4], 1
        rcl     dword [ebp+XS.n+8], 1
        rcl     dword [ebp+XS.n+12], 1
        rcl     dword [ebp+XS.n+16], 1
        rcl     dword [ebp+XS.n+20], 1
        rcl     dword [ebp+XS.r], 1
        rcl     dword [ebp+XS.r+4], 1
        rcl     dword [ebp+XS.r+8], 1
        rcl     dword [ebp+XS.r+12], 1
%endrep
        mov     eax, [ebp+XS.rt]
        mov     edx, [ebp+XS.rt+4]
        mov     ebx, [ebp+XS.rt+8]
        xor     ecx, ecx
        shld    ecx, ebx, 2
        shld    ebx, edx, 2
        shld    edx, eax, 2
        shl     eax, 2
        or      eax, 1
        cmp     [ebp+XS.r+12], ecx
        ja      .ge
        jb      .lt
        cmp     [ebp+XS.r+8], ebx
        ja      .ge
        jb      .lt
        cmp     [ebp+XS.r+4], edx
        ja      .ge
        jb      .lt
        cmp     [ebp+XS.r], eax
        jb      .lt
.ge:    sub     [ebp+XS.r], eax
        sbb     [ebp+XS.r+4], edx
        sbb     [ebp+XS.r+8], ebx
        sbb     [ebp+XS.r+12], ecx
        stc
        jmp     .sh
.lt:    clc
.sh:    rcl     dword [ebp+XS.rt], 1
        rcl     dword [ebp+XS.rt+4], 1
        rcl     dword [ebp+XS.rt+8], 1
        pop     ecx
        dec     ecx
        jnz     .loop
        pop     esi
        mov     eax, [ebp+XS.r]
        or      eax, [ebp+XS.r+4]
        or      eax, [ebp+XS.r+8]
        or      eax, [ebp+XS.r+12]
        mov     eax, [ebp+XS.rt]
        jz      .ns
        or      eax, 1
.ns:    mov     [esi+UN.g], eax
        mov     eax, [ebp+XS.rt+4]
        mov     [esi+UN.lo], eax
        mov     eax, [ebp+XS.rt+8]
        mov     [esi+UN.hi], eax
        pop     ebx
        ret

; --------------------------------------------------------------------------- operations
; All take esi = A, edi = B (extended), ebx = result (extended; may alias A or B).
e_sub:  mov     dword [ebp+XS.subflag], 1
        jmp     addsub
e_add:  mov     dword [ebp+XS.subflag], 0
addsub: call    binop_unpack
        call    special2
        jc      .r
        mov     eax, [ebp+XS.subflag]
        xor     [edi+UN.sign], eax
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_INF
        je      .ainf
        cmp     edx, C_INF
        je      .resb
        cmp     eax, C_ZERO
        je      .azero
        cmp     edx, C_ZERO
        je      .resa
        call    add_core
        mov     edi, esi
        jmp     finish_ext
.ainf:  cmp     edx, C_INF
        jne     .resa
        mov     eax, [esi+UN.sign]
        cmp     eax, [edi+UN.sign]
        je      .resa
        or      dword [ebp+XS.flags], IE
        jmp     st_indef
.azero: cmp     edx, C_ZERO
        jne     .resb
        mov     eax, [esi+UN.sign]
        cmp     eax, [edi+UN.sign]
        je      .resa
        xor     eax, eax
        cmp     dword [ebp+XS.rc], 1
        sete    al
        mov     [esi+UN.sign], eax
        jmp     .resa
.resb:  mov     esi, edi
.resa:  mov     edi, esi
        jmp     finish_ext
.r:     ret

e_mul:  call    binop_unpack
        call    special2
        jc      .r
        mov     eax, [edi+UN.sign]
        xor     [esi+UN.sign], eax
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_INF
        je      .ainf
        cmp     edx, C_INF
        je      .binf
        cmp     eax, C_ZERO
        je      .res
        cmp     edx, C_ZERO
        je      .zero
        call    mul_core
        jmp     .res
.ainf:  cmp     edx, C_ZERO
        je      .ie
        jmp     .res
.binf:  cmp     eax, C_ZERO
        je      .ie
        mov     dword [esi+UN.cls], C_INF
        jmp     .res
.zero:  mov     dword [esi+UN.cls], C_ZERO
.res:   mov     edi, esi
        jmp     finish_ext
.ie:    or      dword [ebp+XS.flags], IE
        jmp     st_indef
.r:     ret

e_div:  call    binop_unpack
        call    special2
        jc      .r
        mov     eax, [edi+UN.sign]
        xor     [esi+UN.sign], eax
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_INF
        je      .ainf
        cmp     edx, C_INF
        je      .zero
        cmp     eax, C_ZERO
        je      .azero
        cmp     edx, C_ZERO
        je      .divz
        call    div_core
        jmp     .res
.ainf:  cmp     edx, C_INF
        je      .ie
        jmp     .res
.azero: cmp     edx, C_ZERO
        je      .ie
        jmp     .res
.divz:  and     dword [ebp+XS.flags], ~DE
        or      dword [ebp+XS.flags], ZE
        mov     dword [esi+UN.cls], C_INF
        jmp     .res
.zero:  mov     dword [esi+UN.cls], C_ZERO
.res:   mov     edi, esi
        jmp     finish_ext
.ie:    or      dword [ebp+XS.flags], IE
        jmp     st_indef
.r:     ret

e_sqrt: lea     edi, [ebp+XS.ua]        ; esi = A -> ebx
        call    unpack
        lea     esi, [ebp+XS.ua]
        call    special1
        jc      .r
        mov     eax, [esi+UN.cls]
        cmp     eax, C_ZERO
        je      .res
        cmp     dword [esi+UN.sign], 0
        jne     .ie
        cmp     eax, C_INF
        je      .res
        call    sqrt_core
.res:   mov     edi, esi
        jmp     finish_ext
.ie:    and     dword [ebp+XS.flags], ~DE   ; invalid wins over denormal
        or      dword [ebp+XS.flags], IE
        jmp     st_indef
.r:     ret

; e_cmp: esi = A, edi = B, eax = 0 ordered (FCOM) / 1 unordered (FUCOM)
; -> eax = condition codes (C3/C2/C0)
e_cmp:  mov     [ebp+XS.cmode], eax
        call    binop_unpack
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_QNAN
        jae     .un
        cmp     edx, C_QNAN
        jae     .un
        mov     eax, [esi+UN.den]
        or      eax, [edi+UN.den]
        or      eax, [ebp+XS.ldde]
        jz      .nd
        or      dword [ebp+XS.flags], DE
.nd:    call    cmp_un
        test    eax, eax
        jz      .eq
        js      .lt
        xor     eax, eax
        ret
.eq:    mov     eax, CC3
        ret
.lt:    mov     eax, CC0
        ret
.un:    cmp     eax, C_SNAN
        jae     .ie
        cmp     edx, C_SNAN
        jae     .ie
        cmp     dword [ebp+XS.cmode], 0
        jne     .nie
.ie:    or      dword [ebp+XS.flags], IE
.nie:   mov     eax, CC0|CC2|CC3
        ret

cmp_un:                                 ; esi, edi (not NaN) -> eax = -1 / 0 / 1
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_ZERO
        jne     .anz
        cmp     edx, C_ZERO
        je      .eq
        cmp     dword [edi+UN.sign], 0
        jne     .gt
        jmp     .lt
.anz:   cmp     edx, C_ZERO
        jne     .bnz
        cmp     dword [esi+UN.sign], 0
        jne     .lt
        jmp     .gt
.bnz:   mov     ecx, [esi+UN.sign]
        cmp     ecx, [edi+UN.sign]
        je      .same
        test    ecx, ecx
        jnz     .lt
        jmp     .gt
.same:  cmp     eax, C_INF
        jne     .afin
        cmp     edx, C_INF
        je      .eq
        jmp     .magt
.afin:  cmp     edx, C_INF
        je      .malt
        mov     eax, [esi+UN.exp]
        cmp     eax, [edi+UN.exp]
        jg      .magt
        jl      .malt
        mov     eax, [esi+UN.hi]
        cmp     eax, [edi+UN.hi]
        ja      .magt
        jb      .malt
        mov     eax, [esi+UN.lo]
        cmp     eax, [edi+UN.lo]
        ja      .magt
        jb      .malt
.eq:    xor     eax, eax
        ret
.magt:  test    ecx, ecx
        jnz     .lt
.gt:    mov     eax, 1
        ret
.malt:  test    ecx, ecx
        jnz     .gt
.lt:    mov     eax, -1
        ret

; e_rndint: esi -> ebx, round to integer with XS.rc
e_rndint:
        lea     edi, [ebp+XS.ua]
        call    unpack
        lea     esi, [ebp+XS.ua]
        call    special1
        jc      .r
        mov     dword [ebp+XS.c1], 0
        cmp     dword [esi+UN.cls], C_FIN
        jne     .res
        mov     ecx, 16383+63
        sub     ecx, [esi+UN.exp]
        jle     .res
        mov     edi, esi
        call    shr_un
        mov     dword [edi+UN.exp], 16383+63
        push    dword [ebp+XS.pc]
        mov     dword [ebp+XS.pc], 3
        call    do_round
        pop     dword [ebp+XS.pc]
        mov     eax, [edi+UN.hi]
        or      eax, [edi+UN.lo]
        jnz     .nz
        mov     dword [edi+UN.cls], C_ZERO
        jmp     .res
.nz:    call    norm_un
.res:   push    dword [ebp+XS.c1]
        mov     edi, esi
        call    finish64
        pop     dword [ebp+XS.c1]
        ret
.r:     ret

; e_toint: esi -> edx:eax integer of ecx bits (16/32/64) with XS.rc; IE + indefinite if
; it does not fit
e_toint:
        mov     [ebp+XS.tmp], ecx
        lea     edi, [ebp+XS.uc]
        call    unpack
        mov     eax, [edi+UN.cls]
        cmp     eax, C_ZERO
        je      .zero
        cmp     eax, C_FIN
        jne     .ie
        mov     ecx, 16383+63
        sub     ecx, [edi+UN.exp]
        jl      .ie
        call    shr_un
        mov     dword [edi+UN.exp], 16383+63
        push    dword [ebp+XS.flags]
        push    dword [ebp+XS.pc]
        mov     dword [ebp+XS.pc], 3
        call    do_round
        pop     dword [ebp+XS.pc]
        pop     dword [ebp+XS.tflags]
        cmp     dword [edi+UN.exp], 16383+63
        jne     .ie0
        mov     eax, [edi+UN.lo]
        mov     edx, [edi+UN.hi]
        mov     ecx, [ebp+XS.tmp]
        mov     ebx, [edi+UN.sign]
        cmp     ecx, 64
        jne     .n64
        test    edx, edx
        jns     .fits
        test    ebx, ebx
        jz      .ie0
        cmp     edx, 0x80000000
        jne     .ie0
        test    eax, eax
        jnz     .ie0
        jmp     .fits
.n64:   test    edx, edx
        jnz     .ie0
        mov     edx, 0x7FFFFFFF
        cmp     ecx, 32
        je      .lim
        mov     edx, 0x7FFF
.lim:   add     edx, ebx                ; one more for a negative result
        cmp     eax, edx
        ja      .ie0
        xor     edx, edx
.fits:  test    ebx, ebx
        jz      .r
        neg     eax
        adc     edx, 0
        neg     edx
.r:     ret
.zero:  xor     eax, eax
        xor     edx, edx
        ret
.ie0:   mov     eax, [ebp+XS.tflags]     ; drop the inexact flag of the rounding
        mov     [ebp+XS.flags], eax
.ie:    or      dword [ebp+XS.flags], IE
        mov     dword [ebp+XS.c1], 0
int_indef:
        mov     ecx, [ebp+XS.tmp]
        xor     eax, eax
        xor     edx, edx
        cmp     ecx, 64
        jne     .i32
        mov     edx, 0x80000000
        ret
.i32:   mov     eax, 0x80000000
        cmp     ecx, 32
        je      .ir
        mov     eax, 0x8000
.ir:    ret

; e_tof32: esi -> eax (single precision, rounded with XS.rc)
e_tof32:
        lea     edi, [ebp+XS.uc]
        call    unpack
        mov     eax, [edi+UN.cls]
        mov     edx, [edi+UN.sign]
        shl     edx, 31
        cmp     eax, C_ZERO
        je      .zero
        cmp     eax, C_INF
        je      .inf
        cmp     eax, C_UNS
        je      .ind
        cmp     eax, C_QNAN
        jb      .fin
        je      .nan
        or      dword [ebp+XS.flags], IE
.nan:   mov     eax, [edi+UN.hi]
        shr     eax, 8
        and     eax, 0x003FFFFF
        or      eax, 0x7FC00000
        or      eax, edx
        ret
.ind:   or      dword [ebp+XS.flags], IE
        mov     eax, 0xFFC00000
        ret
.zero:  mov     eax, edx
        ret
.inf:   mov     eax, edx
        or      eax, 0x7F800000
        ret
.fin:   sub     dword [edi+UN.exp], 16383-127
        mov     dword [ebp+XS.emax], 0xFE
        mov     dword [ebp+XS.scale], 0
        push    dword [ebp+XS.pc]
        mov     dword [ebp+XS.pc], 0
        call    round_core
        pop     dword [ebp+XS.pc]
        mov     edx, [edi+UN.sign]
        shl     edx, 31
        mov     eax, [edi+UN.cls]
        cmp     eax, C_ZERO
        je      .zero
        cmp     eax, C_INF
        je      .inf
        mov     eax, [edi+UN.hi]
        shr     eax, 8
        and     eax, 0x007FFFFF
        mov     ecx, [edi+UN.exp]
        shl     ecx, 23
        or      eax, ecx
        or      eax, edx
        ret

; e_tof64: esi -> edx:eax (double precision)
e_tof64:
        lea     edi, [ebp+XS.uc]
        call    unpack
        mov     eax, [edi+UN.cls]
        mov     ecx, [edi+UN.sign]
        shl     ecx, 31
        cmp     eax, C_ZERO
        je      .zero
        cmp     eax, C_INF
        je      .inf
        cmp     eax, C_UNS
        je      .ind
        cmp     eax, C_QNAN
        jb      .fin
        je      .nan
        or      dword [ebp+XS.flags], IE
.nan:   mov     eax, [edi+UN.lo]
        mov     edx, [edi+UN.hi]
        shrd    eax, edx, 11
        shr     edx, 11
        and     edx, 0x0007FFFF
        or      edx, 0x7FF80000
        or      edx, ecx
        ret
.ind:   or      dword [ebp+XS.flags], IE
        xor     eax, eax
        mov     edx, 0xFFF80000
        ret
.zero:  xor     eax, eax
        mov     edx, ecx
        ret
.inf:   xor     eax, eax
        mov     edx, ecx
        or      edx, 0x7FF00000
        ret
.fin:   sub     dword [edi+UN.exp], 16383-1023
        mov     dword [ebp+XS.emax], 0x7FE
        mov     dword [ebp+XS.scale], 0
        push    dword [ebp+XS.pc]
        mov     dword [ebp+XS.pc], 2
        call    round_core
        pop     dword [ebp+XS.pc]
        mov     ecx, [edi+UN.sign]
        shl     ecx, 31
        mov     eax, [edi+UN.cls]
        cmp     eax, C_ZERO
        je      .zero
        cmp     eax, C_INF
        je      .inf
        mov     eax, [edi+UN.lo]
        mov     edx, [edi+UN.hi]
        shrd    eax, edx, 11
        shr     edx, 11
        and     edx, 0x000FFFFF
        mov     ebx, [edi+UN.exp]
        shl     ebx, 20
        or      edx, ebx
        or      edx, ecx
        ret

; loads: value -> ebx (extended). Exact; SNaN -> IE + quiet, denormal -> DE.
load_f32:                               ; eax = single
        lea     edi, [ebp+XS.uc]
        mov     edx, eax
        shr     edx, 31
        mov     [edi+UN.sign], edx
        mov     ecx, eax
        shr     ecx, 23
        and     ecx, 0xFF
        and     eax, 0x007FFFFF
        shl     eax, 8
        mov     dword [edi+UN.g], 0
        mov     dword [edi+UN.lo], 0
        cmp     ecx, 0xFF
        je      .spec
        test    ecx, ecx
        jz      .zd
        or      eax, 0x80000000
        mov     [edi+UN.hi], eax
        add     ecx, 16383-127
        mov     [edi+UN.exp], ecx
        jmp     pack80
.zd:    mov     [edi+UN.hi], eax
        test    eax, eax
        jz      .zero
        mov     dword [ebp+XS.ldde], DE
        mov     dword [edi+UN.exp], 16383-126
        call    norm_un
        jmp     pack80
.zero:  mov     dword [edi+UN.exp], 0
        jmp     pack80
.spec:  mov     dword [edi+UN.exp], 0x7FFF
        test    eax, eax
        jz      .inf
        or      eax, 0x80000000         ; SNaNs stay signalling (FLD quiets them)
        mov     [edi+UN.hi], eax
        jmp     pack80
.inf:   mov     dword [edi+UN.hi], 0x80000000
        jmp     pack80

load_f64:                               ; edx:eax = double
        lea     edi, [ebp+XS.uc]
        mov     ecx, edx
        shr     ecx, 31
        mov     [edi+UN.sign], ecx
        mov     ecx, edx
        shr     ecx, 20
        and     ecx, 0x7FF
        and     edx, 0x000FFFFF
        shld    edx, eax, 11
        shl     eax, 11
        mov     [edi+UN.lo], eax
        mov     dword [edi+UN.g], 0
        cmp     ecx, 0x7FF
        je      .spec
        test    ecx, ecx
        jz      .zd
        or      edx, 0x80000000
        mov     [edi+UN.hi], edx
        add     ecx, 16383-1023
        mov     [edi+UN.exp], ecx
        jmp     pack80
.zd:    mov     [edi+UN.hi], edx
        or      eax, edx
        jz      .zero
        mov     dword [ebp+XS.ldde], DE
        mov     dword [edi+UN.exp], 16383-1022
        call    norm_un
        jmp     pack80
.zero:  mov     dword [edi+UN.exp], 0
        jmp     pack80
.spec:  mov     dword [edi+UN.exp], 0x7FFF
        mov     ecx, edx
        or      ecx, eax
        jz      .inf
        or      edx, 0x80000000
        mov     [edi+UN.hi], edx
        jmp     pack80
.inf:   mov     dword [edi+UN.hi], 0x80000000
        jmp     pack80

load_i64:                               ; edx:eax = signed integer
        lea     edi, [ebp+XS.uc]
        xor     ecx, ecx
        test    edx, edx
        jns     .pos
        neg     eax
        adc     edx, 0
        neg     edx
        inc     ecx
.pos:   mov     [edi+UN.sign], ecx
mag_pack:                               ; edx:eax = magnitude, UN.sign set, edi = uc
        mov     [edi+UN.lo], eax
        mov     [edi+UN.hi], edx
        mov     dword [edi+UN.g], 0
        or      eax, edx
        jz      .zero
        mov     dword [edi+UN.exp], 16383+63
        call    norm_un
        jmp     pack80
.zero:  mov     dword [edi+UN.exp], 0
        jmp     pack80

; e_scale: esi = ST0, edi = ST1 -> ebx
e_scale:
        call    binop_unpack
        call    special2
        jc      .r
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     edx, C_INF
        je      .binf
        cmp     eax, C_FIN
        jne     .res
        xor     ecx, ecx                ; n = trunc(ST1)
        cmp     edx, C_FIN
        jne     .apply
        mov     eax, [edi+UN.exp]
        sub     eax, 16383
        jl      .apply
        mov     ecx, 0x10000
        cmp     eax, 16
        jge     .sgn
        mov     ecx, 31
        sub     ecx, eax
        mov     eax, [edi+UN.hi]
        shr     eax, cl
        mov     ecx, eax
.sgn:   cmp     dword [edi+UN.sign], 0
        je      .apply
        neg     ecx
.apply: add     [esi+UN.exp], ecx
.res:   mov     edi, esi
        jmp     finish64
.binf:  cmp     dword [edi+UN.sign], 0
        jne     .ninf
        cmp     eax, C_ZERO
        je      .ie
        mov     dword [esi+UN.cls], C_INF
        jmp     .res
.ninf:  cmp     eax, C_INF
        je      .ie
        mov     dword [esi+UN.cls], C_ZERO
        jmp     .res
.ie:    or      dword [ebp+XS.flags], IE
        jmp     st_indef
.r:     ret

; e_prem: esi = ST0, edi = ST1 -> ebx; eax = 0 FPREM (truncating), 1 FPREM1 (nearest).
; Sets the quotient bits in XS.cc, the whole quotient in XS.qhi:qlo.
e_prem:
        mov     [ebp+XS.cmode], eax
        xor     eax, eax
        mov     [ebp+XS.qlo], eax
        mov     [ebp+XS.qhi], eax
        mov     [ebp+XS.cc], eax
        mov     dword [ebp+XS.ccset], CCALL
        call    binop_unpack
        call    special2
        jc      .r
        mov     eax, [esi+UN.cls]
        mov     edx, [edi+UN.cls]
        cmp     eax, C_INF
        je      .ie
        cmp     edx, C_ZERO
        je      .ie
        cmp     eax, C_ZERO
        je      .resa
        cmp     edx, C_INF
        je      .resa
        mov     ecx, [esi+UN.exp]
        sub     ecx, [edi+UN.exp]
        jl      .dneg
        cmp     ecx, 64
        jl      .full
        or      dword [ebp+XS.cc], CC2  ; partial remainder: reduce the exponent
        mov     eax, ecx                ; difference by 32..63
        and     eax, 31
        add     eax, 32
        mov     edx, ecx
        sub     edx, eax
        add     [edi+UN.exp], edx
        mov     ecx, eax
.full:  push    ebx
        mov     eax, [esi+UN.lo]
        mov     edx, [esi+UN.hi]
        xor     ebx, ebx
        inc     ecx
.lp:    test    ebx, ebx
        jnz     .s
        cmp     edx, [edi+UN.hi]
        ja      .s
        jb      .n
        cmp     eax, [edi+UN.lo]
        jb      .n
.s:     sub     eax, [edi+UN.lo]
        sbb     edx, [edi+UN.hi]
        sbb     ebx, 0
        stc
        jmp     .q
.n:     clc
.q:     rcl     dword [ebp+XS.qlo], 1
        rcl     dword [ebp+XS.qhi], 1
        dec     ecx
        jz      .end
        shl     eax, 1
        rcl     edx, 1
        rcl     ebx, 1
        jmp     .lp
.end:   cmp     dword [ebp+XS.cmode], 1
        jne     .nr
        test    dword [ebp+XS.cc], CC2
        jnz     .nr
        push    eax
        push    edx
        xor     ebx, ebx
        shl     eax, 1
        rcl     edx, 1
        rcl     ebx, 1
        test    ebx, ebx
        jnz     .gt
        cmp     edx, [edi+UN.hi]
        ja      .gt
        jb      .le
        cmp     eax, [edi+UN.lo]
        ja      .gt
        jb      .le
        test    dword [ebp+XS.qlo], 1
        jz      .le
.gt:    pop     edx
        pop     eax
        mov     ecx, [edi+UN.lo]
        sub     ecx, eax
        mov     eax, ecx
        mov     ecx, [edi+UN.hi]
        sbb     ecx, edx
        mov     edx, ecx
        add     dword [ebp+XS.qlo], 1
        adc     dword [ebp+XS.qhi], 0
        xor     dword [esi+UN.sign], 1
        jmp     .nr
.le:    pop     edx
        pop     eax
.nr:    pop     ebx
        mov     [esi+UN.lo], eax
        mov     [esi+UN.hi], edx
        mov     dword [esi+UN.g], 0
        mov     ecx, [edi+UN.exp]
        mov     [esi+UN.exp], ecx
        or      eax, edx
        jnz     .nz
        mov     dword [esi+UN.cls], C_ZERO
        jmp     .qb
.nz:    push    edi
        mov     edi, esi
        call    norm_un
        pop     edi
.qb:    test    dword [ebp+XS.cc], CC2
        jnz     .resa
        mov     eax, [ebp+XS.qlo]       ; C0 = Q2, C3 = Q1, C1 = Q0
        xor     edx, edx
        test    eax, 4
        jz      .q1
        or      edx, CC0
.q1:    test    eax, 2
        jz      .q0
        or      edx, CC3
.q0:    test    eax, 1
        jz      .qs
        or      edx, CC1
.qs:    or      [ebp+XS.cc], edx
.resa:  mov     edi, esi
        jmp     finish64
.dneg:  cmp     dword [ebp+XS.cmode], 1 ; |A| < |B|
        jne     .resa
        cmp     ecx, -1
        jne     .resa
        mov     eax, [esi+UN.hi]        ; FPREM1, exponents one apart: if |A| > |B|/2
        cmp     eax, [edi+UN.hi]        ; the quotient rounds to 1
        ja      .one
        jb      .resa
        mov     eax, [esi+UN.lo]
        cmp     eax, [edi+UN.lo]
        jbe     .resa
.one:   mov     eax, [edi+UN.lo]        ; R = 2B - A at A's exponent
        mov     edx, [edi+UN.hi]
        xor     ecx, ecx
        shl     eax, 1
        rcl     edx, 1
        rcl     ecx, 1
        sub     eax, [esi+UN.lo]
        sbb     edx, [esi+UN.hi]
        mov     [esi+UN.lo], eax
        mov     [esi+UN.hi], edx
        xor     dword [esi+UN.sign], 1
        mov     dword [ebp+XS.qlo], 1
        push    edi
        mov     edi, esi
        call    norm_un
        pop     edi
        jmp     .qb
.ie:    or      dword [ebp+XS.flags], IE
        jmp     st_indef
.r:     ret

; =========================================================================== handlers
illegal:
        mov     eax, 3
        ret

ok_done:
        xor     eax, eax
        ret

; --------------------------------------------------------------------------- arithmetic
h_d8m:  mov     ecx, 4
        call    rdmem
        mov     eax, [ebp+XS.mem]
        lea     ebx, [TP(20)]
        call    load_f32
        jmp     arith_mem
h_dcm:  mov     ecx, 8
        call    rdmem
        mov     eax, [ebp+XS.mem]
        mov     edx, [ebp+XS.mem+4]
        lea     ebx, [TP(20)]
        call    load_f64
        jmp     arith_mem
h_dam:  mov     ecx, 4
        call    rdmem
        mov     eax, [ebp+XS.mem]
        cdq
        lea     ebx, [TP(20)]
        call    load_i64
        jmp     arith_mem
h_dem:  mov     ecx, 2
        call    rdmem
        movsx   eax, word [ebp+XS.mem]
        cdq
        lea     ebx, [TP(20)]
        call    load_i64
arith_mem:
        mov     eax, [ebp+XS.modrm]
        shr     eax, 3
        and     eax, 7
        mov     [ebp+XS.kind], eax
        mov     dword [ebp+XS.dsti], 0
        lea     ecx, [TP(20)]
        mov     [ebp+XS.srcp], ecx
        mov     dword [ebp+XS.srcempty], 0
        xor     ecx, ecx
        cmp     eax, 3
        jne     .p
        inc     ecx
.p:     mov     [ebp+XS.popn], ecx
        jmp     do_arith

set_src_st:                             ; ecx = i -> XS.srcp, XS.srcempty
        push    ecx
        call    st_tag
        xor     edx, edx
        cmp     eax, 3
        jne     .ne
        inc     edx
.ne:    mov     [ebp+XS.srcempty], edx
        pop     ecx
        call    st_ptr
        mov     [ebp+XS.srcp], eax
        ret

h_d8r:  mov     [ebp+XS.kind], ecx
        mov     dword [ebp+XS.dsti], 0
        xor     eax, eax
        cmp     ecx, 3
        jne     .p
        inc     eax
.p:     mov     [ebp+XS.popn], eax
        mov     ecx, edx
        call    set_src_st
        jmp     do_arith

h_dcr:  xor     eax, eax
        cmp     ecx, 3
        jne     .p
        inc     eax
.p:     mov     [ebp+XS.popn], eax
dc_common:
        cmp     ecx, 2
        je      .cmp
        cmp     ecx, 3
        je      .cmp
        cmp     ecx, 4
        jb      .k
        xor     ecx, 1
.k:     mov     [ebp+XS.kind], ecx
        mov     [ebp+XS.dsti], edx
        xor     ecx, ecx
        call    set_src_st
        jmp     do_arith
.cmp:   mov     [ebp+XS.kind], ecx
        mov     dword [ebp+XS.dsti], 0
        mov     ecx, edx
        call    set_src_st
        jmp     do_arith

h_der:  mov     dword [ebp+XS.popn], 1
        cmp     ecx, 3
        jne     dc_common
        cmp     edx, 1
        jne     illegal
        mov     dword [ebp+XS.popn], 2
        jmp     dc_common

; do_arith: XS.kind (0 add 1 mul 2 com 3 comp 4 sub 5 subr 6 div 7 divr), XS.dsti,
; XS.srcp/XS.srcempty, XS.popn, XS.cmode
do_arith:
        mov     ecx, [ebp+XS.dsti]
        call    st_tag
        cmp     eax, 3
        je      .uf
        cmp     dword [ebp+XS.srcempty], 0
        jne     .uf
        mov     ecx, [ebp+XS.dsti]
        call    st_ptr
        mov     esi, eax
        mov     edi, [ebp+XS.srcp]
        lea     ebx, [TP(21)]
        mov     eax, [ebp+XS.kind]
        cmp     eax, 2
        je      .cmp
        cmp     eax, 3
        je      .cmp
        cmp     eax, 5
        je      .rev
        cmp     eax, 7
        jne     .fw
.rev:   xchg    esi, edi
.fw:    cmp     eax, 1
        jb      .add
        je      .mul
        cmp     eax, 6
        jae     .div
        call    e_sub
        jmp     .com
.add:   call    e_add
        jmp     .com
.mul:   call    e_mul
        jmp     .com
.div:   call    e_div
.com:   call    unm
        jnz     .done
        mov     ecx, [ebp+XS.dsti]
        lea     esi, [TP(21)]
        call    write_st
        call    cc_arith
        jmp     .pops
.cmp:   mov     eax, [ebp+XS.cmode]
        call    e_cmp
        mov     [ebp+XS.cc], eax
        mov     dword [ebp+XS.ccset], CCALL
        call    unm
        jnz     .done
        jmp     .pops
.uf:    mov     eax, [ebp+XS.kind]
        cmp     eax, 2
        je      .ufc
        cmp     eax, 3
        jne     .ufa
.ufc:   mov     dword [ebp+XS.cc], CC0|CC2|CC3  ; compares: unordered even if unmasked
        mov     dword [ebp+XS.ccset], CCALL
.ufa:   xor     eax, eax
        call    stk_fault
        jz      .done
        mov     eax, [ebp+XS.kind]
        cmp     eax, 2
        je      .ucmp
        cmp     eax, 3
        je      .ucmp
        lea     ebx, [TP(21)]
        call    st_indef
        mov     ecx, [ebp+XS.dsti]
        lea     esi, [TP(21)]
        call    write_st
        jmp     .pops
.ucmp:  mov     dword [ebp+XS.cc], CC0|CC2|CC3
        mov     dword [ebp+XS.ccset], CCALL
.pops:  mov     ecx, [ebp+XS.popn]
.pl:    test    ecx, ecx
        jz      .done
        push    ecx
        call    fpop
        pop     ecx
        dec     ecx
        jmp     .pl
.done:  xor     eax, eax
        ret

; --------------------------------------------------------------------------- loads/stores
ld_push:                                ; push TP(20) unless an unmasked exception
        mov     ecx, 7
        call    st_tag
        cmp     eax, 3
        jne     .full
        mov     eax, [ebp+XS.ldde]
        or      [ebp+XS.flags], eax
.full:  push    dword [ebp+XS.flags]
        and     dword [ebp+XS.flags], ~DE
        call    unm
        pop     dword [ebp+XS.flags]
        jnz     .r
        lea     esi, [TP(20)]
        call    fpush
        call    clr_c1
        test    dword [ebp+XS.flags], SF
        jz      .r
        or      dword [ebp+XS.cc], CC1  ; stack overflow
.r:     xor     eax, eax
        ret

; st0_store: common head for stores of ST(0). CF=1 if ST(0) empty and the store must
; be skipped (unmasked); ZF... returns eax = 1 if empty (masked: store indefinite)
st0_empty:
        xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        jne     .no
        xor     eax, eax
        call    stk_fault
        jz      .abort
        mov     eax, 1
        clc
        ret
.no:    xor     eax, eax
        clc
        ret
.abort: stc
        ret

pop_if:                                 ; pop if XS.popn
        cmp     dword [ebp+XS.popn], 0
        je      .r
        call    fpop
.r:     xor     eax, eax
        ret

h_d9m:  mov     eax, ecx
        and     eax, 1
        mov     [ebp+XS.popn], eax
        cmp     ecx, 0
        je      fld_m32
        cmp     ecx, 2
        je      fst_m32
        cmp     ecx, 3
        je      fst_m32
        cmp     ecx, 4
        je      fldenv
        cmp     ecx, 5
        je      fldcw
        cmp     ecx, 6
        je      fnstenv
        cmp     ecx, 7
        je      fnstcw
        jmp     illegal

fld_m32:
        mov     ecx, 4
        call    rdmem
        mov     eax, [ebp+XS.mem]
        lea     ebx, [TP(20)]
        call    load_f32
        jmp     ld_quiet

fst_m32:
        call    st0_empty
        jc      ok_done
        test    eax, eax
        jz      .val
        mov     eax, 0xFFC00000
        jmp     .wr
.val:   xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        call    e_tof32
        push    eax
        call    unm
        pop     eax
        jnz     ok_done
        push    eax
        call    cc_arith
        pop     eax
.wr:    mov     [ebp+XS.mem], eax
        mov     ecx, 4
        call    wrmem
        jmp     pop_if

h_ddm:  mov     eax, ecx
        and     eax, 1
        mov     [ebp+XS.popn], eax
        cmp     ecx, 0
        je      fld_m64
        cmp     ecx, 2
        je      fst_m64
        cmp     ecx, 3
        je      fst_m64
        cmp     ecx, 4
        je      frstor
        cmp     ecx, 6
        je      fnsave
        cmp     ecx, 7
        je      fnstsw_m
        jmp     illegal

fld_m64:
        mov     ecx, 8
        call    rdmem
        mov     eax, [ebp+XS.mem]
        mov     edx, [ebp+XS.mem+4]
        lea     ebx, [TP(20)]
        call    load_f64
ld_quiet:                               ; FLD m32/m64 of an SNaN: invalid, quieted
        mov     ecx, 7
        call    st_tag
        cmp     eax, 3
        jne     ld_push                 ; stack overflow comes first
        movzx   eax, word [TP(20)+8]
        and     eax, 0x7FFF
        cmp     eax, 0x7FFF
        jne     ld_push
        mov     eax, [TP(20)+4]
        test    eax, 0x40000000
        jnz     ld_push
        and     eax, 0x3FFFFFFF
        or      eax, [TP(20)]
        jz      ld_push
        or      dword [TP(20)+4], 0x40000000
        or      dword [ebp+XS.flags], IE
        jmp     ld_push

fst_m64:
        call    st0_empty
        jc      ok_done
        test    eax, eax
        jz      .val
        xor     eax, eax
        mov     edx, 0xFFF80000
        jmp     .wr
.val:   xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        call    e_tof64
        push    eax
        push    edx
        call    unm
        pop     edx
        pop     eax
        jnz     ok_done
        push    eax
        push    edx
        call    cc_arith
        pop     edx
        pop     eax
.wr:    mov     [ebp+XS.mem], eax
        mov     [ebp+XS.mem+4], edx
        mov     ecx, 8
        call    wrmem
        jmp     pop_if

h_dbm:  mov     eax, ecx
        and     eax, 1
        mov     [ebp+XS.popn], eax
        cmp     ecx, 0
        je      fild_m32
        cmp     ecx, 2
        je      fist_m32
        cmp     ecx, 3
        je      fist_m32
        cmp     ecx, 5
        je      fld_m80
        cmp     ecx, 7
        je      fstp_m80
        jmp     illegal

fild_m32:
        mov     ecx, 4
        call    rdmem
        mov     eax, [ebp+XS.mem]
        cdq
        lea     ebx, [TP(20)]
        call    load_i64
        jmp     ld_push

fist_m32:
        mov     ecx, 32
        jmp     fist_common

fld_m80:
        mov     ecx, 10
        call    rdmem
        lea     esi, [ebp+XS.mem]
        lea     edi, [TP(20)]
        call    copy10
        jmp     ld_push

fstp_m80:
        mov     dword [ebp+XS.popn], 1
        call    st0_empty
        jc      ok_done
        test    eax, eax
        jz      .val
        lea     ebx, [ebp+XS.mem]
        call    st_indef
        jmp     .wr
.val:   xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [ebp+XS.mem]
        call    copy10
        call    clr_c1
.wr:    mov     ecx, 10
        call    wrmem
        jmp     pop_if

h_dfm:  mov     eax, ecx
        and     eax, 1
        mov     [ebp+XS.popn], eax
        cmp     ecx, 0
        je      fild_m16
        cmp     ecx, 2
        je      fist_m16
        cmp     ecx, 3
        je      fist_m16
        cmp     ecx, 4
        je      fbld
        cmp     ecx, 5
        je      fild_m64
        cmp     ecx, 6
        je      fbstp
        cmp     ecx, 7
        je      fistp_m64
        jmp     illegal

fild_m16:
        mov     ecx, 2
        call    rdmem
        movsx   eax, word [ebp+XS.mem]
        cdq
        lea     ebx, [TP(20)]
        call    load_i64
        jmp     ld_push

fild_m64:
        mov     ecx, 8
        call    rdmem
        mov     eax, [ebp+XS.mem]
        mov     edx, [ebp+XS.mem+4]
        lea     ebx, [TP(20)]
        call    load_i64
        jmp     ld_push

fist_m16:
        mov     ecx, 16
        jmp     fist_common
fistp_m64:
        mov     dword [ebp+XS.popn], 1
        mov     ecx, 64
fist_common:
        mov     [ebp+XS.tmp+4], ecx
        call    st0_empty
        jc      ok_done
        test    eax, eax
        jz      .val
        mov     ecx, [ebp+XS.tmp+4]
        mov     [ebp+XS.tmp], ecx
        call    int_indef
        jmp     .wr
.val:   xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        mov     ecx, [ebp+XS.tmp+4]
        call    e_toint
        push    eax
        push    edx
        call    unm
        pop     edx
        pop     eax
        jnz     ok_done
        push    eax
        push    edx
        call    cc_arith
        pop     edx
        pop     eax
.wr:    mov     [ebp+XS.mem], eax
        mov     [ebp+XS.mem+4], edx
        mov     ecx, [ebp+XS.tmp+4]
        shr     ecx, 3
        call    wrmem
        jmp     pop_if

fbld:
        mov     ecx, 10
        call    rdmem
        xor     eax, eax
        xor     edx, edx
        mov     ecx, 8
.l:     push    ecx
        mov     ebx, eax                ; edx:eax *= 100
        mov     eax, edx
        mov     ecx, 100
        mul     ecx
        mov     edi, eax
        mov     eax, ebx
        mul     ecx
        add     edx, edi
        pop     ecx
        movzx   ebx, byte [ebp+XS.mem+ecx]
        mov     edi, ebx
        shr     edi, 4
        and     ebx, 15
        lea     edi, [edi+edi*4]
        lea     ebx, [ebx+edi*2]
        add     eax, ebx
        adc     edx, 0
        dec     ecx
        jns     .l
        lea     edi, [ebp+XS.uc]
        movzx   ecx, byte [ebp+XS.mem+9]
        shr     ecx, 7
        mov     [edi+UN.sign], ecx
        lea     ebx, [TP(20)]
        call    mag_pack
        jmp     ld_push

fbstp:
        mov     dword [ebp+XS.popn], 1
        call    st0_empty
        jc      ok_done
        test    eax, eax
        jnz     .indef
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        mov     al, [esi+9]
        mov     [ebp+XS.tmp+8], al
        push    dword [ebp+XS.flags]
        mov     dword [ebp+XS.flags], 0
        mov     ecx, 64
        call    e_toint
        mov     ecx, [ebp+XS.flags]
        pop     ebx
        or      [ebp+XS.flags], ebx
        test    ecx, IE
        jnz     .ovf
        test    edx, edx                ; magnitude
        jns     .pos
        neg     eax
        adc     edx, 0
        neg     edx
.pos:   cmp     edx, 0x0DE0B6B3         ; must be below 10^18
        ja      .ovf
        jb      .ok
        cmp     eax, 0xA7640000
        jae     .ovf
.ok:    push    eax
        push    edx
        call    unm
        pop     edx
        pop     eax
        jnz     ok_done
        push    eax
        push    edx
        call    cc_arith
        pop     edx
        pop     eax
        xor     edi, edi
.dig:   call    .div10
        mov     ebx, ecx
        call    .div10
        shl     ecx, 4
        or      ebx, ecx
        mov     [ebp+XS.mem+edi], bl
        inc     edi
        cmp     edi, 9
        jb      .dig
        mov     al, [ebp+XS.tmp+8]
        and     al, 0x80
        mov     [ebp+XS.mem+9], al
        jmp     .wr
.ovf:   or      dword [ebp+XS.flags], IE
        call    unm
        jnz     ok_done
.indef: xor     eax, eax
        mov     [ebp+XS.mem], eax
        mov     [ebp+XS.mem+4], eax
        mov     dword [ebp+XS.mem+6], 0xFFFFC000
.wr:    mov     ecx, 10
        call    wrmem
        jmp     pop_if
.div10:                                 ; edx:eax /= 10, ecx = remainder
        push    ebx
        mov     ebx, 10
        mov     ecx, eax
        mov     eax, edx
        xor     edx, edx
        div     ebx
        xchg    eax, ecx
        div     ebx
        xchg    ecx, edx                ; ecx = remainder, edx = high quotient
        pop     ebx
        ret

; --------------------------------------------------------------------------- control
fldcw:  mov     dword [ebp+XS.ctrl], 1
        mov     ecx, 2
        call    rdmem
        mov     edi, [ebp+XS.area]
        mov     ax, [ebp+XS.mem]
        or      ax, 0x40
        mov     [edi], ax
        xor     eax, eax
        ret

fnstcw: mov     dword [ebp+XS.ctrl], 1
        mov     edi, [ebp+XS.area]
        mov     ax, [edi]
        mov     [ebp+XS.mem], ax
        mov     ecx, 2
        call    wrmem
        xor     eax, eax
        ret

fnstsw_m:
        mov     dword [ebp+XS.ctrl], 1
        mov     edi, [ebp+XS.area]
        mov     ax, [edi+4]
        mov     [ebp+XS.mem], ax
        mov     ecx, 2
        call    wrmem
        xor     eax, eax
        ret

env_out:                                ; area -> XS.mem, ecx = length (28 or 14)
        mov     esi, [ebp+XS.area]
        cmp     dword [ebp+XS.opsz], 0
        jne     .e16
        lea     edi, [ebp+XS.mem]
        mov     ecx, 7
.l:     lodsd
        stosd
        loop    .l
        mov     ax, 0xFFFF              ; reserved words
        mov     [ebp+XS.mem+2], ax
        mov     [ebp+XS.mem+6], ax
        mov     [ebp+XS.mem+10], ax
        mov     [ebp+XS.mem+26], ax
        mov     ecx, 28
        ret
.e16:   mov     ax, [esi]
        mov     [ebp+XS.mem], ax
        mov     ax, [esi+4]
        mov     [ebp+XS.mem+2], ax
        mov     ax, [esi+8]
        mov     [ebp+XS.mem+4], ax
        mov     ax, [esi+0x0C]
        mov     [ebp+XS.mem+6], ax
        mov     ax, [esi+0x10]
        mov     [ebp+XS.mem+8], ax
        mov     ax, [esi+0x14]
        mov     [ebp+XS.mem+10], ax
        mov     ax, [esi+0x18]
        mov     [ebp+XS.mem+12], ax
        mov     ecx, 14
        ret

env_in:                                 ; XS.mem -> area; returns ecx = env length
        mov     edi, [ebp+XS.area]
        cmp     dword [ebp+XS.opsz], 0
        jne     .e16
        lea     esi, [ebp+XS.mem]
        mov     ecx, 7
.l:     lodsd
        stosd
        loop    .l
        mov     ecx, 28
        ret
.e16:   movzx   eax, word [ebp+XS.mem]
        mov     [edi], eax
        mov     ax, [ebp+XS.mem+2]
        mov     [edi+4], eax
        mov     ax, [ebp+XS.mem+4]
        mov     [edi+8], eax
        mov     ax, [ebp+XS.mem+6]
        mov     [edi+0x0C], eax
        mov     ax, [ebp+XS.mem+8]
        mov     [edi+0x10], eax
        mov     ax, [ebp+XS.mem+10]
        mov     [edi+0x14], eax
        mov     ax, [ebp+XS.mem+12]
        mov     [edi+0x18], eax
        mov     ecx, 14
        ret

retag:                                  ; recompute the tags of non-empty registers
        xor     ecx, ecx
.l:     push    ecx
        call    st_tag
        cmp     eax, 3
        je      .n
        mov     ecx, [esp]
        call    st_ptr
        mov     esi, eax
        call    tag_val
        mov     ecx, [esp]
        call    set_tag
.n:     pop     ecx
        inc     ecx
        cmp     ecx, 8
        jb      .l
        ret

fnstenv:
        mov     dword [ebp+XS.ctrl], 1
        call    env_out
        call    wrmem
        mov     edi, [ebp+XS.area]
        or      word [edi], 0x3F
        xor     eax, eax
        ret

fldenv: mov     dword [ebp+XS.ctrl], 1
        mov     ecx, 28
        cmp     dword [ebp+XS.opsz], 0
        je      .r
        mov     ecx, 14
.r:     call    rdmem
        call    to_phys
        call    env_in
        call    get_top
        call    rotate_area
        call    retag
        xor     eax, eax
        ret

; rotate_area: eax = n; slot i = old slot (i + n) & 7 (TOP not changed)
rotate_area:
        push    esi
        push    edi
        and     eax, 7
        mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        lea     edi, [TP(15)]
        mov     ecx, 80
        push    esi
        rep movsb
        pop     edi
        lea     ecx, [eax+eax*4]
        shl     ecx, 1
        lea     esi, [TP(15)]
        add     esi, ecx
        neg     ecx
        add     ecx, 80
        rep movsb
        lea     esi, [TP(15)]
        lea     ecx, [eax+eax*4]
        shl     ecx, 1
        rep movsb
        pop     edi
        pop     esi
        ret

to_phys:                                ; slot i = physical register i
        call    get_top
        neg     eax
        jmp     rotate_area

fnsave: mov     dword [ebp+XS.ctrl], 1
        call    env_out
        mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        lea     edi, [ebp+XS.mem+ecx]
        push    ecx
        mov     ecx, 80
        rep movsb
        pop     ecx
        add     ecx, 80
        call    wrmem
        jmp     do_finit

frstor: mov     dword [ebp+XS.ctrl], 1
        mov     ecx, 28+80
        cmp     dword [ebp+XS.opsz], 0
        je      .r
        mov     ecx, 14+80
.r:     call    rdmem
        call    env_in
        lea     esi, [ebp+XS.mem+ecx]
        mov     edi, [ebp+XS.area]
        add     edi, 0x1C
        mov     ecx, 80
        rep movsb
        call    retag
        xor     eax, eax
        ret

do_finit:
        mov     dword [ebp+XS.ctrl], 1
        call    to_phys
        mov     edi, [ebp+XS.area]
        mov     dword [edi], 0x037F
        xor     eax, eax
        mov     [edi+4], eax
        mov     dword [edi+8], 0xFFFF
        mov     [edi+0x0C], eax
        mov     [edi+0x10], eax
        mov     [edi+0x14], eax
        mov     [edi+0x18], eax
        ret

; --------------------------------------------------------------------------- register forms
h_dar:  cmp     ecx, 5
        jne     illegal
        cmp     edx, 1
        jne     illegal
        mov     dword [ebp+XS.cmode], 1 ; FUCOMPP
        mov     dword [ebp+XS.popn], 2
        mov     dword [ebp+XS.kind], 3
        mov     dword [ebp+XS.dsti], 0
        mov     ecx, 1
        call    set_src_st
        jmp     do_arith

h_dbr:  cmp     ecx, 4
        jne     illegal
        cmp     edx, 2
        je      .clex
        cmp     edx, 3
        je      do_finit
        cmp     edx, 5
        jae     illegal
        mov     dword [ebp+XS.ctrl], 1  ; FENI / FDISI / FSETPM: no-ops on a 387
        xor     eax, eax
        ret
.clex:  mov     dword [ebp+XS.ctrl], 1
        mov     edi, [ebp+XS.area]
        and     word [edi+4], 0x7F00
        xor     eax, eax
        ret

h_ddr:  mov     [ebp+XS.dsti], edx
        cmp     ecx, 0
        je      .ffree
        cmp     ecx, 1
        je      fxch
        cmp     ecx, 2
        je      .fst
        cmp     ecx, 3
        je      .fstp
        cmp     ecx, 4
        je      .fucom
        cmp     ecx, 5
        je      .fucom
        jmp     illegal
.ffree: mov     ecx, edx
        mov     edx, 3
        call    set_tag
        xor     eax, eax
        ret
.fst:   mov     dword [ebp+XS.popn], 0
        jmp     fst_st
.fstp:  mov     dword [ebp+XS.popn], 1
        jmp     fst_st
.fucom: mov     dword [ebp+XS.cmode], 1
        sub     ecx, 2                  ; kind 2 / 3
        mov     [ebp+XS.kind], ecx
        xor     eax, eax
        cmp     ecx, 3
        jne     .p
        inc     eax
.p:     mov     [ebp+XS.popn], eax
        mov     dword [ebp+XS.dsti], 0
        mov     ecx, edx
        call    set_src_st
        jmp     do_arith

h_dfr:  mov     [ebp+XS.dsti], edx
        cmp     ecx, 0
        je      .ffreep
        cmp     ecx, 1
        je      fxch
        cmp     ecx, 2
        je      .fstp
        cmp     ecx, 3
        je      .fstp
        cmp     ecx, 4
        jne     illegal
        test    edx, edx
        jnz     illegal
        mov     dword [ebp+XS.ctrl], 1  ; FNSTSW AX
        mov     edi, [ebp+XS.area]
        mov     ax, [edi+4]
        mov     [ebp+XS.regs], ax
        xor     eax, eax
        ret
.ffreep:
        mov     ecx, edx
        mov     edx, 3
        call    set_tag
        call    fpop
        xor     eax, eax
        ret
.fstp:  mov     dword [ebp+XS.popn], 1
        jmp     fst_st

fst_st:                                 ; ST(dsti) = ST(0), pop if popn
        call    st0_empty
        jc      ok_done
        test    eax, eax
        jz      .val
        lea     ebx, [TP(20)]
        call    st_indef
        jmp     .w
.val:   xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(20)]
        call    copy10
        call    clr_c1
.w:     mov     ecx, [ebp+XS.dsti]
        lea     esi, [TP(20)]
        call    write_st
        jmp     pop_if

fxch:   call    clr_c1
        xor     ecx, ecx
        call    st_tag
        mov     ebx, eax
        mov     ecx, [ebp+XS.dsti]
        call    st_tag
        cmp     eax, 3
        je      .uf
        cmp     ebx, 3
        jne     .sw
.uf:    xor     eax, eax
        call    stk_fault
        jz      ok_done
        lea     ebx, [TP(22)]
        call    st_indef
        xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        jne     .e1
        xor     ecx, ecx
        lea     esi, [TP(22)]
        call    write_st
.e1:    mov     ecx, [ebp+XS.dsti]
        call    st_tag
        cmp     eax, 3
        jne     .sw
        mov     ecx, [ebp+XS.dsti]
        lea     esi, [TP(22)]
        call    write_st
.sw:    xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(20)]
        call    copy10
        mov     ecx, [ebp+XS.dsti]
        call    st_ptr
        mov     esi, eax
        xor     ecx, ecx
        call    write_st
        mov     ecx, [ebp+XS.dsti]
        lea     esi, [TP(20)]
        call    write_st
        xor     eax, eax
        ret

h_d9r:  cmp     ecx, 0
        je      .fld
        cmp     ecx, 1
        je      .fxch
        cmp     ecx, 2
        je      .fnop
        cmp     ecx, 3
        je      .fstp1
        cmp     ecx, 4
        je      .g4
        cmp     ecx, 5
        je      fldconst
        mov     ebx, [ebp+XS.cbase]     ; D9 F0..FF
        sub     ecx, 6
        lea     ecx, [edx+ecx*8]
        mov     eax, [ebx + ecx*4 + (tr_tab - x87_base)]
        add     eax, ebx
        jmp     eax
.fld:   mov     ecx, edx
        push    ecx
        call    st_tag
        pop     ecx
        cmp     eax, 3
        jne     .fv
        xor     eax, eax
        call    stk_fault
        jz      ok_done
        lea     ebx, [TP(20)]
        call    st_indef
        jmp     .fp
.fv:    call    st_ptr
        mov     esi, eax
        lea     edi, [TP(20)]
        call    copy10
.fp:    lea     esi, [TP(20)]
        call    fpush
        test    dword [ebp+XS.flags], SF
        jnz     ok_done
        call    clr_c1
        jmp     ok_done
.fxch:  mov     [ebp+XS.dsti], edx
        jmp     fxch
.fnop:  test    edx, edx
        jnz     illegal
        xor     eax, eax
        ret
.fstp1: mov     [ebp+XS.dsti], edx
        mov     dword [ebp+XS.popn], 1
        jmp     fst_st
.g4:    cmp     edx, 0
        je      fchs
        cmp     edx, 1
        je      fabs_
        cmp     edx, 4
        je      ftst
        cmp     edx, 5
        je      fxam
        jmp     illegal

tr_tab: dd      f2xm1 - x87_base, fyl2x - x87_base, fptan - x87_base, fpatan - x87_base
        dd      fxtract - x87_base, fprem1 - x87_base, fdecstp - x87_base, fincstp - x87_base
        dd      fprem - x87_base, fyl2xp1 - x87_base, fsqrt - x87_base, fsincos - x87_base
        dd      frndint - x87_base, fscale - x87_base, fsin - x87_base, fcos - x87_base

fchs:   call    need_st0
        jc      ok_done
        xor     ecx, ecx
        call    st_ptr
        xor     byte [eax+9], 0x80
        call    clr_c1
        jmp     ok_done

fabs_:  call    need_st0
        jc      ok_done
        xor     ecx, ecx
        call    st_ptr
        and     byte [eax+9], 0x7F
        call    clr_c1
        jmp     ok_done

ftst:   xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        jne     .ok
        mov     dword [ebp+XS.cc], CC0|CC2|CC3
        mov     dword [ebp+XS.ccset], CCALL
        xor     eax, eax
        call    stk_fault
        jmp     ok_done
.ok:    xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(20)]
        xor     eax, eax
        mov     [edi], eax
        mov     [edi+4], eax
        mov     [edi+8], ax
        xor     eax, eax
        call    e_cmp
        mov     [ebp+XS.cc], eax
        mov     dword [ebp+XS.ccset], CCALL
        jmp     ok_done

fxam:   mov     dword [ebp+XS.ccset], CCALL
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        xor     edx, edx
        test    byte [esi+9], 0x80
        jz      .s
        mov     edx, CC1
.s:     push    edx
        xor     ecx, ecx
        call    st_tag
        pop     edx
        cmp     eax, 3
        jne     .ne
        or      edx, CC3|CC0
        jmp     .w
.ne:    push    edx
        lea     edi, [ebp+XS.ua]
        call    unpack
        pop     edx
        mov     eax, [edi+UN.cls]
        cmp     eax, C_ZERO
        jne     .c1
        or      edx, CC3
        jmp     .w
.c1:    cmp     eax, C_FIN
        jne     .c2
        or      edx, CC2
        cmp     dword [edi+UN.den], 0
        je      .w
        or      edx, CC3
        jmp     .w
.c2:    cmp     eax, C_INF
        jne     .c3
        or      edx, CC2|CC0
        jmp     .w
.c3:    cmp     eax, C_UNS
        je      .w
        or      edx, CC0                ; NaN
.w:     mov     [ebp+XS.cc], edx
        jmp     ok_done

fldconst:
        cmp     edx, 7
        je      illegal
        lea     edi, [ebp+XS.uc]
        xor     eax, eax
        mov     [edi+UN.sign], eax
        mov     [edi+UN.g], eax
        mov     [edi+UN.lo], eax
        mov     dword [edi+UN.cls], C_FIN
        test    edx, edx
        jnz     .nz
        mov     dword [edi+UN.hi], 0x80000000   ; FLD1
        mov     dword [edi+UN.exp], 16383
        jmp     .pk
.nz:    cmp     edx, 6
        jne     .tab
        mov     [edi+UN.hi], eax                ; FLDZ
        mov     [edi+UN.exp], eax
        mov     dword [edi+UN.cls], C_ZERO
        jmp     .pk
.tab:   LEAK    esi, K_FLDC
        shl     edx, 4
        lea     esi, [esi+edx-16]
        mov     eax, [esi]
        mov     [edi+UN.g], eax
        mov     eax, [esi+4]
        mov     [edi+UN.lo], eax
        mov     eax, [esi+8]
        mov     [edi+UN.hi], eax
        mov     eax, [esi+12]
        mov     [edi+UN.exp], eax
.pk:    push    dword [ebp+XS.flags]
        lea     ebx, [TP(20)]
        call    finish64
        pop     dword [ebp+XS.flags]
        lea     esi, [TP(20)]
        call    fpush
        test    dword [ebp+XS.flags], SF
        jnz     ok_done
        call    clr_c1
        jmp     ok_done

fdecstp:
        call    push_slots
        call    clr_c1
        jmp     ok_done

fincstp:
        call    pop_slots
        call    clr_c1
        jmp     ok_done

fsqrt:  call    need_st0
        jc      ok_done
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     ebx, [TP(21)]
        call    e_sqrt
commit_st0:
        call    unm
        jnz     ok_done
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        call    cc_arith
        jmp     ok_done

frndint:
        call    need_st0
        jc      ok_done
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     ebx, [TP(21)]
        call    e_rndint
        jmp     commit_st0

fscale: xor     ecx, ecx
        call    need_st01
        jc      ok_done
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        mov     ecx, 1
        call    st_ptr
        mov     edi, eax
        lea     ebx, [TP(21)]
        call    e_scale
        jmp     commit_st0

fprem:  xor     eax, eax
        jmp     prem_c
fprem1: mov     eax, 1
prem_c: push    eax
        xor     ecx, ecx
        call    need_st01
        pop     eax
        jc      ok_done
        push    eax
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        mov     ecx, 1
        call    st_ptr
        mov     edi, eax
        pop     eax
        lea     ebx, [TP(21)]
        call    e_prem
        call    unm
        jnz     ok_done
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        jmp     ok_done

fxtract:
        xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        jne     .have
        xor     eax, eax
        call    stk_fault
        jz      ok_done
        lea     ebx, [TP(21)]
        call    st_indef
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        lea     esi, [TP(21)]
        call    fpush
        jmp     ok_done
.have:  mov     ecx, 7
        call    st_tag
        cmp     eax, 3
        je      .room
        mov     eax, 1
        call    stk_fault
        jz      ok_done
        lea     ebx, [TP(21)]
        call    st_indef
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        lea     esi, [TP(21)]
        call    fpush
        jmp     ok_done
.room:  xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [ebp+XS.ua]
        call    unpack
        lea     esi, [ebp+XS.ua]
        lea     ebx, [TP(20)]
        call    special1
        jc      .nan
        mov     eax, [esi+UN.cls]
        cmp     eax, C_ZERO
        je      .zero
        cmp     eax, C_INF
        je      .inf
        mov     eax, [esi+UN.exp]       ; finite: exponent and significand
        sub     eax, 16383
        mov     dword [esi+UN.exp], 16383
        push    eax
        mov     edi, esi
        lea     ebx, [TP(20)]
        call    pack80
        pop     eax
        cdq
        lea     ebx, [TP(21)]
        call    load_i64
        jmp     .commit
.zero:  or      dword [ebp+XS.flags], ZE
        lea     edi, [TP(20)]           ; significand +-0
        mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        call    copy10
        lea     ebx, [TP(21)]           ; exponent -inf
        mov     dword [ebx], 0
        mov     dword [ebx+4], 0x80000000
        mov     word [ebx+8], 0xFFFF
        jmp     .commit
.inf:   mov     esi, [ebp+XS.area]
        add     esi, 0x1C
        lea     edi, [TP(20)]
        call    copy10
        lea     ebx, [TP(21)]
        mov     dword [ebx], 0
        mov     dword [ebx+4], 0x80000000
        mov     word [ebx+8], 0x7FFF
        jmp     .commit
.nan:   lea     esi, [TP(20)]
        lea     edi, [TP(21)]
        call    copy10
.commit:
        call    unm
        jnz     ok_done
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        lea     esi, [TP(20)]
        call    fpush
        call    clr_c1
        jmp     ok_done

; --------------------------------------------------------------------------- transcendental
ictx_enter:
        mov     eax, [ebp+XS.rc]
        mov     [ebp+XS.sv_rc], eax
        mov     eax, [ebp+XS.pc]
        mov     [ebp+XS.sv_pc], eax
        mov     eax, [ebp+XS.flags]
        mov     [ebp+XS.sv_flags], eax
        mov     eax, [ebp+XS.cw]
        mov     [ebp+XS.sv_cw], eax
        mov     eax, [ebp+XS.cc]
        mov     [ebp+XS.sv_cc], eax
        mov     eax, [ebp+XS.ccset]
        mov     [ebp+XS.sv_ccset], eax
        xor     eax, eax
        mov     [ebp+XS.rc], eax
        mov     [ebp+XS.flags], eax
        mov     dword [ebp+XS.pc], 3
        or      dword [ebp+XS.cw], 0x3F
        ret

ictx_leave:
        mov     eax, [ebp+XS.flags]
        and     eax, PE
        or      eax, [ebp+XS.sv_flags]
        mov     [ebp+XS.flags], eax
        mov     eax, [ebp+XS.sv_rc]
        mov     [ebp+XS.rc], eax
        mov     eax, [ebp+XS.sv_pc]
        mov     [ebp+XS.pc], eax
        mov     eax, [ebp+XS.sv_cw]
        mov     [ebp+XS.cw], eax
        mov     eax, [ebp+XS.sv_cc]
        mov     [ebp+XS.cc], eax
        mov     eax, [ebp+XS.sv_ccset]
        mov     [ebp+XS.ccset], eax
        mov     dword [ebp+XS.c1], 0
        ret

; horner: esi = z, edi = coefficients (highest first, 16 bytes apart), ecx = count,
; ebx = result
horner:
        mov     [ebp+XS.hz], esi
        mov     [ebp+XS.hptr], edi
        mov     [ebp+XS.hcnt], ecx
        mov     [ebp+XS.hres], ebx
        mov     esi, edi
        mov     edi, ebx
        call    copy10
.l:     dec     dword [ebp+XS.hcnt]
        jz      .done
        add     dword [ebp+XS.hptr], 16
        mov     esi, [ebp+XS.hres]
        mov     edi, [ebp+XS.hz]
        mov     ebx, esi
        call    e_mul
        mov     esi, [ebp+XS.hres]
        mov     edi, [ebp+XS.hptr]
        mov     ebx, esi
        call    e_add
        jmp     .l
.done:  ret

tiny_ue:                                ; TP(21) denormal (nonzero) -> UE, PE
        test    word [TP(21)+8], 0x7FFF
        jnz     .r
        mov     eax, [TP(21)]
        mov     edx, [TP(21)+4]
        mov     ecx, eax
        or      ecx, edx
        jz      .r
        or      dword [ebp+XS.flags], UE|PE
        test    dword [ebp+XS.cw], UE
        jnz     .r
        mov     ecx, 1+24576            ; unmasked: normalized, exponent + 24576
.n:     test    edx, edx
        js      .d
        shld    edx, eax, 1
        shl     eax, 1
        dec     ecx
        jmp     .n
.d:     mov     [TP(21)], eax
        mov     [TP(21)+4], edx
        or      [TP(21)+8], cx
.r:     ret

; tiny_adj: ebx = finite nonzero temp holding the result rounded to nearest; the true
; value is slightly smaller (eax = 0) or larger (eax = 1) in magnitude. Applies RC.
tiny_adj:
        or      dword [ebp+XS.flags], PE
        mov     ecx, [ebp+XS.rc]
        test    ecx, ecx
        jz      .r
        mov     dl, [ebx+9]
        cmp     ecx, 3
        je      .tz
        cmp     ecx, 1
        jne     .up
        test    dl, dl                  ; down: toward zero for positive values
        jns     .tz
        jmp     .away
.up:    test    dl, dl
        js      .tz
.away:  test    eax, eax
        jz      .r
        add     dword [ebx], 1          ; one ulp larger
        adc     dword [ebx+4], 0
        jnc     .nc
        mov     dword [ebx+4], 0x80000000
        inc     word [ebx+8]
        ret
.nc:    test    word [ebx+8], 0x7FFF
        jnz     .r
        test    byte [ebx+7], 0x80
        jz      .r
        inc     word [ebx+8]            ; denormal became normal
        ret
.tz:    test    eax, eax
        jnz     .r
        sub     dword [ebx], 1          ; one ulp smaller
        sbb     dword [ebx+4], 0
        test    word [ebx+8], 0x7FFF
        jz      .r                      ; denormal stays denormal
        test    byte [ebx+7], 0x80
        jnz     .r
        mov     ax, [ebx+8]
        and     ax, 0x7FFF
        cmp     ax, 1
        jne     .renorm
        dec     word [ebx+8]            ; smallest normal -> largest denormal
        ret
.renorm:
        shl     dword [ebx], 1
        rcl     dword [ebx+4], 1
        or      dword [ebx], 1
        dec     word [ebx+8]
.r:     ret

scale_by:                               ; ebx = esi * 2^ecx, rounded to 64 bits
        push    ecx
        lea     edi, [ebp+XS.uc]
        call    unpack
        pop     ecx
        cmp     dword [edi+UN.cls], C_FIN
        jne     .f
        add     [edi+UN.exp], ecx
.f:     jmp     finish64

negt:                                   ; ebx = temp: flip the sign
        xor     byte [ebx+9], 0x80
        ret

; tr_sincos: T0 = x (finite, nonzero) -> T1 = sin x, T2 = cos x. CF=1 if |x| >= 2^63.
tr_sincos:
        movzx   eax, word [TP(0)+8]
        and     eax, 0x7FFF
        cmp     eax, 16383+63
        jae     .oor
        mov     dword [ebp+XS.kq], 0
        TCOPY   3, 0
        and     byte [TP(3)+9], 0x7F
        lea     esi, [TP(3)]
        LEAK    edi, K_PI4
        xor     eax, eax
        call    e_cmp
        test    eax, eax
        jnz     .small                  ; |x| <= pi/4
        lea     esi, [TP(0)]
        LEAK    edi, K_PI2
        lea     ebx, [TP(3)]
        mov     eax, 1
        call    e_prem                  ; r = x - k*P, |r| <= P/2
        mov     eax, [ebp+XS.qlo]
        mov     edx, [ebp+XS.qhi]
        test    byte [TP(0)+9], 0x80
        jz      .kp
        neg     eax
        adc     edx, 0
        neg     edx
.kp:    mov     [ebp+XS.kq], eax
        lea     ebx, [TP(4)]
        call    load_i64
        FOPK    e_mul, 4, K_PI2LO, 4    ; r -= k * (pi/2 - P)
        FOP     e_sub, 3, 4, 3
        jmp     .eval
.small: TCOPY   3, 0
.eval:  FOP     e_mul, 3, 3, 5          ; z = r*r
        lea     esi, [TP(5)]
        LEAK    edi, SINC
        mov     ecx, NSIN
        lea     ebx, [TP(6)]
        call    horner
        FOP     e_mul, 6, 5, 6
        FOP     e_mul, 6, 3, 6
        FOP     e_add, 3, 6, 6          ; T6 = sin r
        lea     esi, [TP(5)]
        LEAK    edi, COSC
        mov     ecx, NCOS
        lea     ebx, [TP(7)]
        call    horner
        FOP     e_mul, 7, 5, 7
        FOPKA   e_add, K_ONE, 7, 7      ; T7 = cos r
        mov     eax, [ebp+XS.kq]
        and     eax, 3
        jz      .q0
        cmp     eax, 2
        jb      .q1
        je      .q2
        TCOPY   1, 7                    ; 3: sin = -cos r, cos = sin r
        lea     ebx, [TP(1)]
        call    negt
        TCOPY   2, 6
        clc
        ret
.q0:    TCOPY   1, 6
        TCOPY   2, 7
        clc
        ret
.q1:    TCOPY   1, 7                    ; sin = cos r, cos = -sin r
        TCOPY   2, 6
        lea     ebx, [TP(2)]
        call    negt
        clc
        ret
.q2:    TCOPY   1, 6
        TCOPY   2, 7
        lea     ebx, [TP(1)]
        call    negt
        lea     ebx, [TP(2)]
        call    negt
        clc
        ret
.oor:   stc
        ret

; trig_head: common start of FSIN/FCOS/FSINCOS/FPTAN. ST(0) -> T0, classified.
; Returns eax = class (C_ZERO, C_FIN) or -1 if the result (NaN/invalid) is in TP(21).
trig_head:
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(0)]
        call    copy10
        lea     esi, [TP(0)]
        lea     edi, [ebp+XS.ua]
        call    unpack
        lea     esi, [ebp+XS.ua]
        lea     ebx, [TP(21)]
        call    special1
        jc      .x
        mov     eax, [esi+UN.cls]
        cmp     eax, C_INF
        jne     .r
        or      dword [ebp+XS.flags], IE
        lea     ebx, [TP(21)]
        call    st_indef
.x:     mov     eax, -1
.r:     ret

c2_out: or      dword [ebp+XS.ccset], CC2
        or      dword [ebp+XS.cc], CC2
        jmp     ok_done

c2_clr: or      dword [ebp+XS.ccset], CC2
        and     dword [ebp+XS.cc], ~CC2
        ret

fsin:   mov     dword [ebp+XS.kind], 0
        jmp     sincos1
fcos:   mov     dword [ebp+XS.kind], 1
sincos1:
        call    need_st0
        jc      ok_done
        call    trig_head
        cmp     eax, -1
        je      .done
        cmp     eax, C_ZERO
        jne     .fin
        cmp     dword [ebp+XS.kind], 0
        je      .z
        KCOPY   21, K_ONE
        jmp     .done
.z:     TCOPY   21, 0
        jmp     .done
.fin:   movzx   eax, word [TP(0)+8]
        and     eax, 0x7FFF
        cmp     eax, 16383-33
        jae     .norm
        cmp     dword [ebp+XS.kind], 0
        jne     .tcos
        TCOPY   21, 0                   ; sin x = x - x^3/6
        call    tiny_ue
        xor     eax, eax
        lea     ebx, [TP(21)]
        call    tiny_adj
        jmp     .done
.tcos:  KCOPY   21, K_ONE               ; cos x = 1 - x^2/2
        xor     eax, eax
        lea     ebx, [TP(21)]
        call    tiny_adj
        jmp     .done
.norm:  call    ictx_enter
        call    tr_sincos
        jc      .oor
        call    ictx_leave
        TCOPY   21, 1
        cmp     dword [ebp+XS.kind], 0
        je      .ue
        TCOPY   21, 2
.ue:    call    tiny_ue
.done:  call    c2_clr
        call    unm
        jnz     ok_done
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        call    cc_arith
        jmp     ok_done
.oor:   call    ictx_leave
        jmp     c2_out

fsincos:
        mov     dword [ebp+XS.kind], 2
        jmp     sincos2
fptan:  mov     dword [ebp+XS.kind], 3
sincos2:                                ; ST0 = sin / tan, push cos / 1
        xor     ecx, ecx
        call    st_tag
        cmp     eax, 3
        jne     .have
        xor     eax, eax                ; empty ST(0): indefinite in ST(0), pushed
        jmp     .fault
.have:  mov     ecx, 7
        call    st_tag
        cmp     eax, 3
        je      .room
        mov     eax, 1
.fault: call    stk_fault
        jz      ok_done
        lea     ebx, [TP(21)]
        call    st_indef
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        lea     esi, [TP(21)]
        call    fpush
        jmp     ok_done
.room:  call    trig_head
        cmp     eax, -1
        jne     .val
        TCOPY   22, 21                  ; invalid / NaN: both results
        jmp     .done
.val:   push    eax
        KCOPY   22, K_ONE
        pop     eax
        cmp     eax, C_ZERO
        jne     .fin
        TCOPY   21, 0                   ; sin 0 = tan 0 = 0, cos 0 = 1
        jmp     .done
.fin:   movzx   eax, word [TP(0)+8]
        and     eax, 0x7FFF
        cmp     eax, 16383-33
        jae     .norm
        TCOPY   21, 0                   ; sin x / tan x = x -+ ...
        call    tiny_ue
        xor     eax, eax
        cmp     dword [ebp+XS.kind], 3
        sete    al
        lea     ebx, [TP(21)]
        call    tiny_adj
        cmp     dword [ebp+XS.kind], 3
        je      .done
        xor     eax, eax
        lea     ebx, [TP(22)]           ; cos x = 1 - x^2/2
        call    tiny_adj
        jmp     .done
.norm:  call    ictx_enter
        call    tr_sincos
        jc      .oor
        cmp     dword [ebp+XS.kind], 2
        jne     .tan
        TCOPY   21, 1
        TCOPY   22, 2
        jmp     .left
.tan:   FOP     e_div, 1, 2, 21
.left:  call    ictx_leave
        call    tiny_ue
.done:  call    c2_clr
        call    unm
        jnz     ok_done
        xor     ecx, ecx
        lea     esi, [TP(21)]
        call    write_st
        lea     esi, [TP(22)]
        call    fpush
        call    cc_arith
        jmp     ok_done
.oor:   call    ictx_leave
        jmp     c2_out

; tr_atan01: T10 = t in [0, 1] -> T11 = atan t
tr_atan01:
        FOPK    e_mul, 10, K_EIGHT, 12
        lea     esi, [TP(12)]
        mov     ecx, 32
        call    e_toint                 ; i = round(8t)
        mov     [ebp+XS.ai], eax
        cdq
        lea     ebx, [TP(13)]
        call    load_i64
        FOPK    e_mul, 13, K_EIGHTH, 13 ; c = i/8
        FOP     e_mul, 10, 13, 14
        FOPKA   e_add, K_ONE, 14, 14    ; 1 + t*c
        FOP     e_sub, 10, 13, 12
        FOP     e_div, 12, 14, 12       ; u = (t - c)/(1 + t*c)
        FOP     e_mul, 12, 12, 13       ; z
        lea     esi, [TP(13)]
        LEAK    edi, ATNC
        mov     ecx, NATN
        lea     ebx, [TP(14)]
        call    horner
        FOP     e_mul, 14, 13, 14
        FOP     e_mul, 14, 12, 14
        FOP     e_add, 12, 14, 14       ; atan u
        mov     eax, [ebp+XS.ai]
        shl     eax, 4
        LEAK    esi, ATNTAB
        add     esi, eax
        lea     edi, [TP(14)]
        lea     ebx, [TP(11)]
        call    e_add
        ret

; tr_log2: T0 = x (finite, > 0) -> T1 = log2 x
tr_log2:
        lea     esi, [TP(0)]
        lea     edi, [ebp+XS.uc]
        call    unpack
        mov     eax, [edi+UN.exp]
        sub     eax, 16383
        mov     ecx, [edi+UN.hi]
        mov     edx, [edi+UN.lo]
        mov     [TP(3)], edx
        mov     [TP(3)+4], ecx
        mov     word [TP(3)+8], 16383
        cmp     ecx, 0xB504F333         ; m > sqrt 2: use m/2
        ja      .half
        jb      .ok
        cmp     edx, 0xF9DE6484
        jbe     .ok
.half:  mov     word [TP(3)+8], 16382
        inc     eax
.ok:    mov     [ebp+XS.tmp+12], eax
        FOPK    e_sub, 3, K_ONE, 4      ; m - 1
        FOPK    e_add, 3, K_ONE, 5      ; m + 1
        FOP     e_div, 4, 5, 4          ; s
        call    lnser                   ; T6 = 2 log2e * atanh-series(s) = log2 m
        mov     eax, [ebp+XS.tmp+12]
        cdq
        lea     ebx, [TP(7)]
        call    load_i64
        FOP     e_add, 7, 6, 1
        ret

lnser:                                  ; T4 = s -> T6 = (2/ln2)(s + s^3/3 + ...)
        FOP     e_mul, 4, 4, 5
        lea     esi, [TP(5)]
        LEAK    edi, LNC
        mov     ecx, NLN
        lea     ebx, [TP(6)]
        call    horner
        FOP     e_mul, 6, 5, 6
        FOP     e_mul, 6, 4, 6
        FOP     e_add, 4, 6, 6
        FOPK    e_mul, 6, K_2LOG2E, 6
        ret

; tr_log2p1: T0 = x -> T1 = log2(1 + x)
tr_log2p1:
        movzx   eax, word [TP(0)+8]
        and     eax, 0x7FFF
        cmp     eax, 16383-2
        jb      .ser                    ; |x| < 1/4: series in x/(2+x)
        FOPK    e_add, 0, K_ONE, 0
        jmp     tr_log2
.ser:   FOPK    e_add, 0, K_TWO, 5
        FOP     e_div, 0, 5, 4          ; s = x/(2 + x)
        call    lnser
        TCOPY   1, 6
        ret

; tr_exp2m1: T0 = x -> T1 = 2^x - 1
tr_exp2m1:
        FOPK    e_mul, 0, K_LN2, 3
        FOPK    e_mul, 3, K_SIXTEENTH, 3
        lea     esi, [TP(3)]
        LEAK    edi, EXPC
        mov     ecx, NEXP
        lea     ebx, [TP(4)]
        call    horner
        FOP     e_mul, 3, 3, 5
        FOP     e_mul, 5, 4, 5
        FOP     e_add, 3, 5, 5          ; e = expm1(t/16)
        mov     dword [ebp+XS.tmp+12], 4
.sq:    FOPK    e_add, 5, K_TWO, 6      ; e = e(e + 2)
        FOP     e_mul, 5, 6, 5
        dec     dword [ebp+XS.tmp+12]
        jnz     .sq
        TCOPY   1, 5
        ret

f2xm1:  call    need_st0
        jc      ok_done
        xor     ecx, ecx
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(0)]
        call    copy10
        lea     esi, [TP(0)]
        lea     edi, [ebp+XS.ua]
        call    unpack
        lea     esi, [ebp+XS.ua]
        lea     ebx, [TP(21)]
        call    special1
        jc      commit_st0
        mov     eax, [esi+UN.cls]
        cmp     eax, C_ZERO
        je      .same
        cmp     eax, C_INF
        jne     .fin
        cmp     dword [esi+UN.sign], 0
        je      .same
        KCOPY   21, K_ONE               ; 2^-inf - 1 = -1
        lea     ebx, [TP(21)]
        call    negt
        jmp     commit_st0
.same:  TCOPY   21, 0
        jmp     commit_st0
.fin:   cmp     dword [esi+UN.exp], 16383
        jl      .inr
        jg      .oor
        cmp     dword [esi+UN.hi], 0x80000000
        jne     .oor
        cmp     dword [esi+UN.lo], 0
        je      .inr
.oor:   or      dword [ebp+XS.flags], PE
        jmp     .same
.inr:   cmp     dword [esi+UN.exp], 16383-70
        jge     .big
        push    dword [ebp+XS.pc]       ; tiny x: 2^x - 1 = x ln 2 to working precision
        mov     dword [ebp+XS.pc], 3
        FOPK    e_mul, 0, K_LN2, 21
        pop     dword [ebp+XS.pc]
        or      dword [ebp+XS.flags], PE
        jmp     commit_st0
.big:   call    ictx_enter
        call    tr_exp2m1
        call    ictx_leave
        TCOPY   21, 1
        call    tiny_ue
        jmp     commit_st0

; two-operand transcendental: result into ST(1), then pop
fpatan: mov     dword [ebp+XS.kind], 0
        jmp     two_op
fyl2x:  mov     dword [ebp+XS.kind], 1
        jmp     two_op
fyl2xp1:
        mov     dword [ebp+XS.kind], 2
two_op: mov     ecx, 1
        call    need_st01
        jc      .pop
        xor     ecx, ecx                ; T0 = x = ST0, T8 = y = ST1
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(0)]
        call    copy10
        mov     ecx, 1
        call    st_ptr
        mov     esi, eax
        lea     edi, [TP(8)]
        call    copy10
        lea     esi, [TP(8)]            ; NaN / unsupported / denormal checks
        lea     edi, [TP(0)]
        call    binop_unpack
        lea     ebx, [TP(21)]
        call    special2
        jc      .commit
        mov     eax, [ebp+XS.flags]
        mov     [ebp+XS.tflags], eax
        mov     dword [ebp+XS.kq], 0
        mov     eax, [ebp+XS.kind]
        test    eax, eax
        jz      .atan
        cmp     eax, 1
        je      .yl2x
        ; --- FYL2XP1: l = log2(1 + x)
        mov     eax, [edi+UN.cls]
        cmp     eax, C_FIN
        je      .l1fin
        cmp     eax, C_ZERO
        je      .lzero                  ; log2(1 +- 0) = +-0
        cmp     dword [edi+UN.sign], 0  ; +inf -> +inf, -inf invalid
        jne     .ie
        jmp     .lsame
.l1fin: cmp     dword [edi+UN.sign], 0
        je      .l1ok
        cmp     dword [edi+UN.exp], 16383
        jge     .ie                     ; x <= -1
.l1ok:  cmp     dword [edi+UN.exp], 16383-40
        jge     .l1go
        mov     dword [ebp+XS.kq], 1    ; tiny x: work on x * 2^16000
        call    ictx_enter
        lea     esi, [TP(0)]
        mov     ecx, 16000
        lea     ebx, [TP(0)]
        call    scale_by
        jmp     .l1c
.l1go:  call    ictx_enter
.l1c:   call    tr_log2p1
        call    ictx_leave
        jmp     .mul
.lzero: TCOPY   1, 0
        jmp     .mul
.lsame: TCOPY   1, 0
        jmp     .mul
.yl2x:  ; --- FYL2X: l = log2 x
        mov     eax, [edi+UN.cls]
        cmp     eax, C_ZERO
        je      .xzero
        cmp     dword [edi+UN.sign], 0
        jne     .ie
        cmp     eax, C_INF
        je      .lsame
        call    ictx_enter
        call    tr_log2
        call    ictx_leave
        jmp     .mul
.xzero: mov     eax, [esi+UN.cls]       ; y finite nonzero: divide by zero
        cmp     eax, C_FIN
        jne     .xz2
        and     dword [ebp+XS.flags], ~DE
        or      dword [ebp+XS.flags], ZE
.xz2:   lea     ebx, [TP(1)]            ; l = -inf
        mov     dword [ebx], 0
        mov     dword [ebx+4], 0x80000000
        mov     word [ebx+8], 0xFFFF
.mul:   movzx   eax, word [TP(8)+8]     ; y = 0 or inf: the result is exact
        and     eax, 0x7FFF
        cmp     eax, 0x7FFF
        je      .exact
        test    eax, eax
        jnz     .mul2
        mov     eax, [TP(8)]
        or      eax, [TP(8)+4]
        jnz     .mul2
.exact: mov     eax, [ebp+XS.tflags]
        mov     [ebp+XS.flags], eax
.mul2:  push    dword [ebp+XS.pc]       ; result = y * l
        mov     dword [ebp+XS.pc], 3
        FOP     e_mul, 8, 1, 21
        cmp     dword [ebp+XS.kq], 0
        je      .mul3
        lea     esi, [TP(21)]
        mov     ecx, -16000
        lea     ebx, [TP(21)]
        call    scale_by
.mul3:  pop     dword [ebp+XS.pc]
        jmp     .commit
.ie:    and     dword [ebp+XS.flags], ~DE
        or      dword [ebp+XS.flags], IE
        lea     ebx, [TP(21)]
        call    st_indef
        jmp     .commit
.atan:  ; --- FPATAN: atan2(y = T8, x = T0)
        mov     eax, [esi+UN.cls]       ; y
        mov     edx, [edi+UN.cls]       ; x
        mov     ecx, [esi+UN.sign]
        mov     [ebp+XS.tmp+8], ecx     ; sign of y
        mov     ecx, [edi+UN.sign]
        mov     [ebp+XS.tmp+12], ecx    ; sign of x
        cmp     eax, C_ZERO
        je      .y0
        cmp     eax, C_INF
        je      .yinf
        cmp     edx, C_ZERO
        je      .pi2
        cmp     edx, C_INF
        je      .xinf
        cmp     dword [ebp+XS.tmp+12], 0
        jne     .full
        mov     eax, [esi+UN.exp]
        sub     eax, [edi+UN.exp]
        cmp     eax, -40
        jge     .full
        push    dword [ebp+XS.pc]       ; atan t = t to working precision
        mov     dword [ebp+XS.pc], 3
        FOP     e_div, 8, 0, 21
        pop     dword [ebp+XS.pc]
        or      dword [ebp+XS.flags], PE
        jmp     .commit
.full:  call    ictx_enter              ; both finite nonzero
        TCOPY   3, 8
        and     byte [TP(3)+9], 0x7F    ; |y|
        TCOPY   4, 0
        and     byte [TP(4)+9], 0x7F    ; |x|
        lea     esi, [TP(3)]
        lea     edi, [TP(4)]
        xor     eax, eax
        call    e_cmp
        test    eax, eax
        jnz     .noswap                 ; |y| <= |x|
        FOP     e_div, 4, 3, 10
        call    tr_atan01
        FOPKA   e_sub, K_PI2, 11, 11
        jmp     .quad
.noswap:
        FOP     e_div, 3, 4, 10
        call    tr_atan01
.quad:  cmp     dword [ebp+XS.tmp+12], 0
        je      .ys
        FOPKA   e_sub, K_PI, 11, 11
.ys:    TCOPY   21, 11
        call    ictx_leave
        jmp     .ysign
.y0:    cmp     dword [ebp+XS.tmp+12], 0        ; y = 0: +0 / +x -> 0, else pi
        jne     .pi
        TCOPY   21, 8
        jmp     .commit
.pi:    KCOPY   21, K_PI
        jmp     .ysign
.pi2:   KCOPY   21, K_PI2
        jmp     .ysign
.yinf:  cmp     edx, C_INF
        jne     .pi2
        KCOPY   21, K_PI4
        cmp     dword [ebp+XS.tmp+12], 0
        je      .ysign
        KCOPY   21, K_3PI4
        jmp     .ysign
.xinf:  cmp     dword [ebp+XS.tmp+12], 0
        jne     .pi
        lea     ebx, [TP(21)]           ; +-0, exact
        mov     dword [ebx], 0
        mov     dword [ebx+4], 0
        mov     word [ebx+8], 0
        cmp     dword [ebp+XS.tmp+8], 0
        je      .commit
        call    negt
        jmp     .commit
.ysign: cmp     dword [ebp+XS.tmp+8], 0
        je      .pe
        lea     ebx, [TP(21)]
        call    negt
.pe:    or      dword [ebp+XS.flags], PE
.commit:
        call    unm
        jnz     ok_done
        mov     ecx, 1
        lea     esi, [TP(21)]
        call    write_st
        call    fpop
        call    cc_arith
        jmp     ok_done
.pop:   test    dword [ebp+XS.cw], IE   ; masked stack fault: ST(1) = indefinite, pop
        jz      ok_done
        call    fpop
        jmp     ok_done

%include "x87const.inc"
