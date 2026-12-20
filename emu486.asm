; emu486.asm - invalid-opcode (#UD) handler that emulates 486 instructions on a 386
; for the Windows NT 4.0 SP6 kernel (NTOSKRNL.EXE, 2004 build).
;
; Emulated: CMPXCHG (0F B0/B1), XADD (0F C0/C1), BSWAP (0F C8-CF),
;           CMPXCHG8B (0F C7 /1), INVLPG (0F 01 /7, ring 0), INVD/WBINVD (ring 0).
; Anything else is passed to the original KiTrap06.
;
; Memory operands: pages are checked through the page-table self map. If a page is
; not present, or (for user addresses) not writable - e.g. copy-on-write - the
; handler calls MmAccessFault(Store, Address, PreviousMode, NULL) with interrupts
; enabled and retries. The read-modify-write itself runs with interrupts disabled,
; which keeps it atomic on a uniprocessor and guarantees no page fault inside it.
;
; Also: a hook on Ke386CallBios. A 386 has no CR0.WP, so kernel-mode writes ignore
; read-only user PTEs. Ke386CallBios writes its INT/BOP stub, VDM TIB and V86 stack
; into the copy-on-write view of low memory at 0x10000-0x13FFF; without WP those
; writes land in the shared physical pages behind the view and corrupt memory NT is
; using elsewhere. The hook first takes a write fault on every page there that is not
; writable, so the memory manager makes private copies, exactly as a 486 would.
;
; And a hook on MmAccessFault: when a fault leaves a user page mapped copy-on-write
; (present, read-only, PTE bit 9), it immediately takes a write fault on it too, so the
; process gets its private copy before any kernel-mode write can reach the shared page.
;
; Entry points (fixed offsets): ORIGIN+0 #UD handler, ORIGIN+5 Ke386CallBios hook,
;                               ORIGIN+10 MmAccessFault hook.
;
; Assembled with: nasm -f bin -DORIGIN=0x... -DKITRAP06=0x... -DMMACCESSFAULT=0x...
;                 -DKE386CALLBIOS=0x...

BITS 32
ORG ORIGIN

        jmp     near emu486_trap06      ; ORIGIN+0: IDT vector 6
        jmp     near callbios_hook      ; ORIGIN+5: Ke386CallBios entry
        jmp     near mmaf_hook          ; ORIGIN+10: MmAccessFault entry
%ifdef X87
        jmp     near x87_entry          ; ORIGIN+15: KiTrap07, no coprocessor (x87glue.asm)
        jmp     near x87_thrinit        ; ORIGIN+20: KiInitializeContextThread, no NPX
%endif

PTE_BASE    equ 0xC0000000
PDE_BASE    equ 0xC0300000
EFL_IF      equ 0x200
EFL_VM      equ 0x20000
ARITH_FLAGS equ 0x8D5                   ; OF SF ZF AF PF CF

; ---- stack frame, relative to ebp ----
LOC     equ 64                          ; locals size
F_FS    equ LOC+0
F_ES    equ LOC+4
F_DS    equ LOC+8
F_EDI   equ LOC+12                      ; pushad block: EDI ESI EBP ESP EBX EDX ECX EAX
F_EBX   equ F_EDI+16
F_EDX   equ F_EDI+20
F_ECX   equ F_EDI+24
F_EAX   equ F_EDI+28
F_EIP   equ LOC+44                      ; hardware iret frame
F_CS    equ LOC+48
F_EFL   equ LOC+52
F_UESP  equ LOC+56                      ; only valid when coming from ring 3
F_USS   equ LOC+60

; ---- locals ----
V_NEXT  equ 0                           ; linear address of next instruction
V_SEG   equ 4                           ; segment-override prefix byte, 0 = none
V_OPSZ  equ 8                           ; 1 if 66h prefix seen
V_USER  equ 12                          ; 1 if trap came from ring 3
V_OP    equ 16                          ; second opcode byte
V_MOD   equ 20
V_REG   equ 24
V_RM    equ 28
V_ISMEM equ 32
V_ADDR  equ 36                          ; linear address of memory operand
V_SIZE  equ 40                          ; operand size in bytes
V_TRIES equ 44
V_DEFSS equ 48                          ; default segment is SS
V_FLAGS equ 52                          ; flags produced by the emulated op

emu486_trap06:
        test    dword [esp+8], EFL_VM   ; V86 mode: leave to NT (BOP handling etc.)
        jnz     near chain_raw
        pushad
        push    ds
        push    es
        push    fs
        mov     ax, 0x23
        mov     ds, ax
        mov     es, ax
        mov     ax, 0x30                ; KGDT_R0_PCR
        mov     fs, ax
        sub     esp, LOC
        mov     ebp, esp
        cld
%ifdef CRUMB                            ; debug: CMOS 40h #UD count, 42h last #UD eip
        mov     cl, 0x40
        call    crumb_inc
        mov     edx, [ebp+F_EIP]
        mov     cl, 0x42
        call    crumb_w32
%endif
        mov     edi, ebp                ; zero the locals
        xor     eax, eax
        mov     ecx, LOC/4
        rep stosd

        movzx   eax, word [ebp+F_CS]
        cmp     eax, 0x08               ; KGDT_R0_CODE
        je      .cs_ok
        cmp     eax, 0x1B               ; KGDT_R3_CODE | 3
        jne     near chain
        mov     dword [ebp+V_USER], 1
.cs_ok:
        mov     esi, [ebp+F_EIP]
        cmp     dword [ebp+V_USER], 0
        je      .prefixes
        cmp     esi, 0x7FFF0000
        jae     near chain

.prefixes:
        mov     ecx, 6
.pfx:
        lodsb
        cmp     al, 0x0F
        je      .opcode
        cmp     al, 0xF0                ; LOCK: atomic anyway (interrupts off)
        je      .pnext
        cmp     al, 0x66
        jne     .p_seg
        mov     byte [ebp+V_OPSZ], 1
        jmp     .pnext
.p_seg:
        cmp     al, 0x26
        je      .p_set
        cmp     al, 0x2E
        je      .p_set
        cmp     al, 0x36
        je      .p_set
        cmp     al, 0x3E
        je      .p_set
        cmp     al, 0x64
        je      .p_set
        cmp     al, 0x65
        jne     near chain
.p_set:
        mov     [ebp+V_SEG], al
.pnext:
        loop    .pfx
        jmp     chain

.opcode:
        lodsb
        movzx   eax, al
        mov     [ebp+V_OP], eax
        cmp     al, 0xB0
        je      near op_cmpxchg
        cmp     al, 0xB1
        je      near op_cmpxchg
        cmp     al, 0xC0
        je      near op_xadd
        cmp     al, 0xC1
        je      near op_xadd
        cmp     al, 0xC7
        je      near op_cmpxchg8b
        cmp     al, 0x01
        je      near op_invlpg
        cmp     al, 0x08
        je      near op_cache
        cmp     al, 0x09
        je      near op_cache
%ifdef XP
        cmp     al, 0xA2
        je      near op_cpuid
%endif
        cmp     al, 0xC8
        jb      chain
        cmp     al, 0xCF
        jbe     near op_bswap
        jmp     chain

; ---------------------------------------------------------------------------
done:
        mov     esi, [ebp+V_NEXT]
        mov     [ebp+F_EIP], esi
        mov     esp, ebp
        add     esp, LOC
        pop     fs
        pop     es
        pop     ds
        popad
        iretd

chain:
%ifdef CRUMB                            ; debug: CMOS 46h last chained eip, 4Ah count, 4Ch opcode
        mov     edx, [ebp+F_EIP]
        mov     cl, 0x46
        call    crumb_w32
        mov     cl, 0x4A
        call    crumb_inc
        mov     al, 0x4C
        out     0x70, al
        mov     al, [ebp+V_OP]
        out     0x71, al
%endif
        mov     esp, ebp
        add     esp, LOC
        pop     fs
        pop     es
        pop     ds
        popad
chain_raw:
        jmp     KITRAP06

merge_flags:                            ; copy arithmetic flags from V_FLAGS into the frame
        mov     eax, [ebp+V_FLAGS]
        and     eax, ARITH_FLAGS
        mov     ecx, [ebp+F_EFL]
        and     ecx, ~ARITH_FLAGS
        or      ecx, eax
        mov     [ebp+F_EFL], ecx
        ret

; ---------------------------------------------------------------------------
; common set-up for the r/m,reg forms (CMPXCHG / XADD)
setup_rm:
        mov     dword [ebp+V_SIZE], 1
        test    byte [ebp+V_OP], 1
        jz      .sz
        mov     dword [ebp+V_SIZE], 4
        cmp     byte [ebp+V_OPSZ], 0
        je      .sz
        mov     dword [ebp+V_SIZE], 2
.sz:
        call    decode_modrm
        jc      .fail
        mov     [ebp+V_NEXT], esi
        cmp     dword [ebp+V_SIZE], 1
        je      .mem
        cmp     dword [ebp+V_REG], 4    ; refuse to write ESP
        je      .fail
        cmp     dword [ebp+V_ISMEM], 0
        jne     .mem
        cmp     dword [ebp+V_RM], 4
        je      .fail
.mem:
        cmp     dword [ebp+V_ISMEM], 0
        je      .ok
        call    ensure_access
        jc      .fail
.ok:
        clc
        ret
.fail:
        stc
        ret

op_cmpxchg:
        call    setup_rm
        jc      chain
        call    load_dest
        mov     ebx, eax                ; ebx = dest
        mov     edx, [ebp+V_REG]
        call    get_reg_sized
        mov     edi, eax                ; edi = src
        xor     edx, edx
        call    get_reg_sized           ; eax = AL/AX/EAX
        mov     ecx, [ebp+V_SIZE]
        cmp     ecx, 1
        jne     .c2
        cmp     al, bl
        jmp     .cf
.c2:    cmp     ecx, 2
        jne     .c4
        cmp     ax, bx
        jmp     .cf
.c4:    cmp     eax, ebx
.cf:    pushfd
        pop     dword [ebp+V_FLAGS]
        test    dword [ebp+V_FLAGS], 0x40
        jz      .ne
        mov     eax, edi                ; equal: dest = src
        call    store_dest
        jmp     .fl
.ne:    mov     eax, ebx                ; not equal: dest rewritten, acc = dest
        call    store_dest
        mov     eax, ebx
        xor     edx, edx
        call    set_reg_sized
.fl:    call    merge_flags
        jmp     done

op_xadd:
        call    setup_rm
        jc      chain
        call    load_dest
        mov     ebx, eax                ; ebx = dest
        mov     edx, [ebp+V_REG]
        call    get_reg_sized
        mov     ecx, eax                ; ecx = src
        mov     eax, ebx
        cmp     dword [ebp+V_SIZE], 1
        jne     .a2
        add     al, cl
        jmp     .af
.a2:    cmp     dword [ebp+V_SIZE], 2
        jne     .a4
        add     ax, cx
        jmp     .af
.a4:    add     eax, ecx
.af:    pushfd
        pop     dword [ebp+V_FLAGS]
        push    eax                     ; sum
        mov     eax, ebx
        mov     edx, [ebp+V_REG]
        call    set_reg_sized           ; src = old dest
        pop     eax
        call    store_dest              ; dest = sum (written last, as on a 486)
        call    merge_flags
        jmp     done

op_bswap:
        cmp     byte [ebp+V_OPSZ], 0
        jne     chain
        mov     [ebp+V_NEXT], esi
        mov     edx, [ebp+V_OP]
        sub     edx, 0xC8
        cmp     edx, 4
        je      chain
        mov     dword [ebp+V_SIZE], 4
        push    edx
        call    get_reg_sized
        pop     edx
        xchg    al, ah
        rol     eax, 16
        xchg    al, ah
        call    set_reg_sized
        jmp     done

op_cmpxchg8b:
        call    decode_modrm
        jc      chain
        mov     [ebp+V_NEXT], esi
        cmp     dword [ebp+V_ISMEM], 0
        je      chain
        cmp     dword [ebp+V_REG], 1
        jne     chain
        mov     dword [ebp+V_SIZE], 8
        call    ensure_access
        jc      chain
        mov     edi, [ebp+V_ADDR]
        mov     eax, [edi]
        mov     edx, [edi+4]
        cmp     eax, [ebp+F_EAX]
        jne     .ne
        cmp     edx, [ebp+F_EDX]
        jne     .ne
        mov     eax, [ebp+F_EBX]
        mov     [edi], eax
        mov     eax, [ebp+F_ECX]
        mov     [edi+4], eax
        or      dword [ebp+F_EFL], 0x40
        jmp     done
.ne:    mov     [edi], eax              ; locked write-back of the old value
        mov     [edi+4], edx
        mov     [ebp+F_EAX], eax
        mov     [ebp+F_EDX], edx
        and     dword [ebp+F_EFL], ~0x40
        jmp     done

op_invlpg:
        cmp     dword [ebp+V_USER], 0
        jne     chain
        call    decode_modrm
        jc      chain
        mov     [ebp+V_NEXT], esi
        cmp     dword [ebp+V_ISMEM], 0
        je      chain
        cmp     dword [ebp+V_REG], 7
        jne     chain
        mov     eax, cr3                ; 386: flush the whole TLB
        mov     cr3, eax
        jmp     done

op_cache:                               ; INVD / WBINVD: no on-chip cache on a 386
        cmp     dword [ebp+V_USER], 0
        jne     chain
        mov     [ebp+V_NEXT], esi
        jmp     done

%ifdef XP
; CPUID, for code that runs it without checking EFLAGS.ID first (fips.sys does).
; Reports what a 386 would if it had CPUID: Intel, family 3, no feature bits.
op_cpuid:
        mov     [ebp+V_NEXT], esi
        cmp     dword [ebp+F_EAX], 0
        jne     .leaf1
        mov     dword [ebp+F_EAX], 1            ; highest standard leaf
        mov     dword [ebp+F_EBX], 'Genu'
        mov     dword [ebp+F_EDX], 'ineI'
        mov     dword [ebp+F_ECX], 'ntel'
        jmp     done
.leaf1:
        mov     dword [ebp+F_EAX], 0x300        ; family 3, model 0, stepping 0
        xor     eax, eax
        mov     [ebp+F_EBX], eax
        mov     [ebp+F_ECX], eax
        mov     [ebp+F_EDX], eax
        jmp     done
%endif

; ---------------------------------------------------------------------------
; decode_modrm: esi -> ModRM byte. Fills V_MOD/V_REG/V_RM/V_ISMEM/V_ADDR.
; Advances esi past ModRM/SIB/displacement. CF=1 on failure.
decode_modrm:
        lodsb
        movzx   eax, al
        mov     edx, eax
        shr     edx, 6
        mov     [ebp+V_MOD], edx
        mov     edx, eax
        shr     edx, 3
        and     edx, 7
        mov     [ebp+V_REG], edx
        and     eax, 7
        mov     [ebp+V_RM], eax
        cmp     dword [ebp+V_MOD], 3
        jne     .mem
        mov     dword [ebp+V_ISMEM], 0
        clc
        ret
.mem:
        mov     dword [ebp+V_ISMEM], 1
        xor     ebx, ebx                ; effective address accumulator
        cmp     eax, 4
        jne     .nosib
        lodsb                           ; SIB
        movzx   eax, al
        mov     ecx, eax
        shr     ecx, 6                  ; scale
        mov     edx, eax
        shr     edx, 3
        and     edx, 7                  ; index
        cmp     edx, 4
        je      .noidx
        push    eax
        call    get_reg32
        shl     eax, cl
        add     ebx, eax
        pop     eax
.noidx:
        and     eax, 7                  ; base
        cmp     eax, 5
        jne     .sbase
        cmp     dword [ebp+V_MOD], 0
        jne     .sbase
        lodsd
        add     ebx, eax
        jmp     .disp
.sbase:
        cmp     eax, 4
        je      .sss
        cmp     eax, 5
        jne     .sreg
.sss:   mov     dword [ebp+V_DEFSS], 1
.sreg:  mov     edx, eax
        call    get_reg32
        add     ebx, eax
        jmp     .disp
.nosib:
        cmp     eax, 5
        jne     .rmreg
        cmp     dword [ebp+V_MOD], 0
        jne     .rmreg
        lodsd                           ; [disp32]
        add     ebx, eax
        jmp     .disp
.rmreg:
        cmp     eax, 5
        jne     .rmr2
        mov     dword [ebp+V_DEFSS], 1
.rmr2:  mov     edx, eax
        call    get_reg32
        add     ebx, eax
.disp:
        mov     eax, [ebp+V_MOD]
        cmp     eax, 1
        jne     .d32
        lodsb
        movsx   eax, al
        add     ebx, eax
        jmp     .seg
.d32:   cmp     eax, 2
        jne     .seg
        lodsd
        add     ebx, eax
.seg:
        movzx   eax, byte [ebp+V_SEG]
        test    eax, eax
        jnz     .ovr
        cmp     dword [ebp+V_DEFSS], 0
        jne     .use_ss
.use_ds:
        mov     eax, [ebp+F_DS]
        jmp     .have
.use_ss:
        cmp     dword [ebp+V_USER], 0
        je      .kss
        mov     eax, [ebp+F_USS]
        jmp     .have
.kss:   mov     eax, 0x10
        jmp     .have
.ovr:
        cmp     al, 0x3E
        je      .use_ds
        cmp     al, 0x36
        je      .use_ss
        cmp     al, 0x26
        jne     .o2
        mov     eax, [ebp+F_ES]
        jmp     .have
.o2:    cmp     al, 0x2E
        jne     .o3
        mov     eax, [ebp+F_CS]
        jmp     .have
.o3:    cmp     al, 0x64
        jne     .o4
        mov     eax, [ebp+F_FS]
        jmp     .have
.o4:    xor     eax, eax                ; GS: not touched by this handler
        mov     ax, gs
.have:
        and     eax, 0xFFFF
        call    seg_base
        jc      .bad
        add     ebx, eax
        mov     [ebp+V_ADDR], ebx
        clc
        ret
.bad:   stc
        ret

; seg_base: eax = selector -> eax = segment base. CF=1 for a null selector.
seg_base:
        cmp     eax, 0x08
        je      .zero
        cmp     eax, 0x10
        je      .zero
        cmp     eax, 0x1B
        je      .zero
        cmp     eax, 0x23
        je      .zero
        test    eax, 0xFFFC
        jz      .null
        push    edx
        sub     esp, 8
        sgdt    [esp]
        mov     edx, [esp+2]            ; GDT base
        add     esp, 8
        test    eax, 4
        jz      .read
        push    eax                     ; LDT selector: find the LDT through the GDT
        xor     eax, eax
        sldt    ax
        test    eax, 0xFFFC
        jz      .nullpop
        and     eax, 0xFFF8
        call    desc_base               ; eax = LDT base
        mov     edx, eax
        pop     eax
.read:
        and     eax, 0xFFF8
        call    desc_base
        pop     edx
        clc
        ret
.nullpop:
        pop     eax
        pop     edx
.null:  stc
        ret
.zero:  xor     eax, eax
        clc
        ret

desc_base:                              ; edx = table, eax = offset -> eax = base
        push    ecx
        lea     ecx, [edx+eax]
        movzx   eax, word [ecx+2]
        push    ebx
        movzx   ebx, byte [ecx+4]
        shl     ebx, 16
        or      eax, ebx
        movzx   ebx, byte [ecx+7]
        shl     ebx, 24
        or      eax, ebx
        pop     ebx
        pop     ecx
        ret

; ---------------------------------------------------------------------------
; register access. Register r lives at [ebp + F_EDI + 28 - 4r].
real_esp:
        cmp     dword [ebp+V_USER], 0
        je      .k
        mov     eax, [ebp+F_UESP]
        ret
.k:     lea     eax, [ebp+F_UESP]       ; ESP before the ring-0 trap
        ret

get_reg32:                              ; edx = reg -> eax (edx preserved)
        cmp     edx, 4
        je      real_esp
        push    edx
        neg     edx
        mov     eax, [ebp+F_EDI+28+edx*4]
        pop     edx
        ret

slot_of:                                ; edx = reg -> edx = address of saved register
        neg     edx
        lea     edx, [ebp+F_EDI+28+edx*4]
        ret

get_reg_sized:                          ; edx = reg, V_SIZE -> eax (edx clobbered)
        cmp     dword [ebp+V_SIZE], 1
        jne     .w
        cmp     edx, 4
        jae     .hi
        call    slot_of
        movzx   eax, byte [edx]
        ret
.hi:    sub     edx, 4
        call    slot_of
        movzx   eax, byte [edx+1]
        ret
.w:     call    slot_of
        cmp     dword [ebp+V_SIZE], 2
        jne     .d
        movzx   eax, word [edx]
        ret
.d:     mov     eax, [edx]
        ret

set_reg_sized:                          ; edx = reg, eax = value (edx clobbered)
        cmp     dword [ebp+V_SIZE], 1
        jne     .w
        cmp     edx, 4
        jae     .hi
        call    slot_of
        mov     [edx], al
        ret
.hi:    sub     edx, 4
        call    slot_of
        mov     [edx+1], al
        ret
.w:     call    slot_of
        cmp     dword [ebp+V_SIZE], 2
        jne     .d
        mov     [edx], ax
        ret
.d:     mov     [edx], eax
        ret

load_dest:                              ; -> eax
        cmp     dword [ebp+V_ISMEM], 0
        je      .reg
        mov     edx, [ebp+V_ADDR]
        cmp     dword [ebp+V_SIZE], 1
        jne     .m2
        movzx   eax, byte [edx]
        ret
.m2:    cmp     dword [ebp+V_SIZE], 2
        jne     .m4
        movzx   eax, word [edx]
        ret
.m4:    mov     eax, [edx]
        ret
.reg:   mov     edx, [ebp+V_RM]
        jmp     get_reg_sized

store_dest:                             ; eax = value
        cmp     dword [ebp+V_ISMEM], 0
        je      .reg
        mov     edx, [ebp+V_ADDR]
        cmp     dword [ebp+V_SIZE], 1
        jne     .m2
        mov     [edx], al
        ret
.m2:    cmp     dword [ebp+V_SIZE], 2
        jne     .m4
        mov     [edx], ax
        ret
.m4:    mov     [edx], eax
        ret
.reg:   mov     edx, [ebp+V_RM]
        jmp     set_reg_sized

; ---------------------------------------------------------------------------
; ensure_access: make [V_ADDR, V_ADDR+V_SIZE) present and writable. Returns with
; interrupts disabled. CF=1 if the access must not be emulated.
ensure_access:
.again:
        mov     eax, [ebp+V_ADDR]
        call    check_page
        test    ecx, ecx
        jnz     .bad
        mov     eax, [ebp+V_ADDR]
        add     eax, [ebp+V_SIZE]
        dec     eax
        call    check_page
        test    ecx, ecx
        jnz     .bad
        clc
        ret
.bad:
        cmp     ecx, 2
        je      .fail
        test    dword [ebp+F_EFL], EFL_IF   ; can't take a page fault if the
        jz      .fail                       ; interrupted code had interrupts off
        inc     dword [ebp+V_TRIES]
        cmp     dword [ebp+V_TRIES], 8
        ja      .fail
        sti
        push    0                       ; TrapInformation
        push    dword [ebp+V_USER]      ; PreviousMode
        push    eax                     ; VirtualAddress
        push    1                       ; StoreInstruction
        call    MMACCESSFAULT
        cli
        test    eax, eax
        js      .fail
        jmp     .again
.fail:
        stc
        ret

; check_page: eax = linear address -> ecx = 0 ok, 1 needs a fault, 2 refuse.
; Uses the page-table self map. eax preserved.
check_page:
        push    edx
        cmp     dword [ebp+V_USER], 0
        je      .k
        cmp     eax, 0x7FFF0000         ; user code may not touch system space
        jae     .refuse
.k:
        mov     edx, eax
        shr     edx, 22
        mov     edx, [PDE_BASE+edx*4]
        test    dl, 1
        jz      .fault
        cmp     dword [ebp+V_USER], 0
        je      .pte
        test    dl, 4
        jz      .refuse
.pte:
        mov     edx, eax
        shr     edx, 12
        mov     edx, [PTE_BASE+edx*4]
        test    dl, 1
        jz      .fault
        cmp     dword [ebp+V_USER], 0
        je      .kern
        test    dl, 4
        jz      .refuse
        jmp     .rw
.kern:
        cmp     eax, 0x80000000         ; kernel writing kernel memory: 386 ignores R/W
        jae     .ok
.rw:
        test    dl, 2                   ; user page must be writable (breaks copy-on-write)
        jz      .fault
.ok:
        xor     ecx, ecx
        pop     edx
        ret
.fault:
        mov     ecx, 1
        pop     edx
        ret
.refuse:
        mov     ecx, 2
        pop     edx
        ret

; ---------------------------------------------------------------------------
; Ke386CallBios hook: make the V86 work area (0x10000-0x13FFF) private and
; writable before the kernel writes into it, then run the original routine.
V86_LO  equ 0x10000
V86_HI  equ 0x14000

callbios_hook:
        push    esi
        mov     esi, V86_LO
.page:
        mov     edx, esi
        shr     edx, 22
        mov     edx, [PDE_BASE+edx*4]
        test    dl, 1
        jz      .fault
        mov     edx, esi
        shr     edx, 12
        mov     edx, [PTE_BASE+edx*4]
        test    dl, 1
        jz      .fault
        test    dl, 2
        jnz     .next
.fault:
        push    0                       ; TrapInformation
        push    0                       ; PreviousMode = KernelMode
        push    esi                     ; VirtualAddress
        push    1                       ; StoreInstruction
        call    MMACCESSFAULT
.next:
        add     esi, 0x1000
        cmp     esi, V86_HI
        jb      .page
        pop     esi
%ifdef XP
; Windows XP: the hook sits on the 'call _SEH_prolog' at Ke386CallBios+7, because the
; push imm32 before it carries a relocation. Run the prologue call from here; it
; returns here with the frame built exactly as in place, then continue after it.
%ifdef CRUMB_CB
        call    .pc                     ; position-independent: the kernel is relocated
.pc:    pop     eax
        mov     edx, [esp+8]            ; caller's return address (above scope, 0x30)
        mov     [eax + cb_saved - .pc], edx
        add     eax, cb_epilog - .pc
        mov     [esp+8], eax
%endif
        call    SEH_PROLOG
        jmp     KE386CALLBIOS+12
%ifdef CRUMB_CB
; debug: CMOS 0x70 = calls, 0x74 = last status, 0x78 = first failing status,
; 0x7C = number of the first failing call. (Writes the code section: no CR0.WP on a 386.)
cb_saved dd 0
cb_epilog:
        sub     esp, 4                  ; slot for the real return address
        pushfd
        cli
        push    eax
        push    ecx
        push    edx
        mov     al, 0x70
        out     0x70, al
        in      al, 0x71
        inc     al
        mov     ah, al
        mov     al, 0x70
        out     0x70, al
        mov     al, ah
        out     0x71, al
        mov     edx, [esp+8]
        mov     cl, 0x74
        call    cmos_w32
        mov     edx, [esp+8]
        test    edx, edx
        jns     .ok
        mov     al, 0x7C
        out     0x70, al
        in      al, 0x71
        test    al, al
        jnz     .ok
        mov     cl, 0x78
        call    cmos_w32
        mov     al, 0x70
        out     0x70, al
        in      al, 0x71
        mov     ah, al
        mov     al, 0x7C
        out     0x70, al
        mov     al, ah
        out     0x71, al
.ok:    call    .p2
.p2:    pop     edx
        mov     edx, [edx + cb_saved - .p2]
        mov     [esp+16], edx
        pop     edx
        pop     ecx
        pop     eax
        popfd
        ret
cmos_w32:                               ; cl = first CMOS index, edx = value
        mov     ch, 4
.l:     mov     al, cl
        out     0x70, al
        mov     al, dl
        out     0x71, al
        shr     edx, 8
        inc     cl
        dec     ch
        jnz     .l
        ret
%endif
%endif
callbios_call:
        push    dword [esp+8]           ; Context
        push    dword [esp+8]           ; BiosCommand
        call    callbios_orig
callbios_ret:
        ret     8
callbios_orig:
%ifdef W2K
        push    ebp                     ; Windows 2000: SEH prologue, first 5 bytes
        mov     ebp, esp
        push    -1
        jmp     KE386CALLBIOS+5
%else
        mov     eax, [fs:0]             ; first instruction of Ke386CallBios (6 bytes)
        jmp     KE386CALLBIOS+6
%endif

; ---------------------------------------------------------------------------
; MmAccessFault(Store, Address, PreviousMode, TrapInformation) hook.
PTE_COW equ 0x200                       ; software CopyOnWrite bit in an x86 NT PTE

mmaf_hook:
%ifdef CRUMB                            ; debug: CMOS 50h call count, 52h last address,
        pushfd                          ; 56h caller
        cli
        push    eax
        push    ecx
        push    edx
        mov     cl, 0x50
        call    crumb_inc
        mov     cl, 0x52                ; same page as the last fault: 5Fh repeat count
        call    crumb_r32
        xor     edx, [esp+24]
        and     edx, 0xFFFFF000
        jnz     .newpg
        mov     cl, 0x5F
        call    crumb_inc
.newpg: mov     edx, [esp+24]
        mov     cl, 0x52
        call    crumb_w32
        mov     edx, [esp+16]
        mov     cl, 0x56
        call    crumb_w32
        mov     al, 0x5A                ; 5Ah FaultStatus
        out     0x70, al
        mov     al, [esp+20]
        out     0x71, al
        pop     edx
        pop     ecx
        pop     eax
        popfd
        push    dword [esp+16]
        push    dword [esp+16]
        push    dword [esp+16]
        push    dword [esp+16]
        call    .real
        pushfd                          ; 5Bh status of the last call
        cli
        push    eax
        push    ecx
        push    edx
        mov     edx, eax
        mov     cl, 0x5B
        call    crumb_w32
        mov     al, 0x61                ; 61h PreviousMode
        out     0x70, al
        mov     al, [esp+28]
        out     0x71, al
        mov     edx, [esp+24]           ; 62h PTE, 66h PDE of the address after the call
        shr     edx, 22
        mov     edx, [PDE_BASE+edx*4]
        mov     cl, 0x66
        call    crumb_w32
        mov     edx, [esp+24]
        shr     edx, 22
        test    byte [PDE_BASE+edx*4], 1
        jz      .nopte
        mov     edx, [esp+24]
        shr     edx, 12
        mov     edx, [PTE_BASE+edx*4]
        mov     cl, 0x62
        call    crumb_w32
.nopte: mov     edx, [esp+32]           ; trap frame: 6Ah error code, 6Bh eip
        test    edx, edx
        jz      .notf
        cmp     edx, 0x80000000
        jb      .notf
        mov     al, 0x6A
        out     0x70, al
        mov     al, [edx+0x64]
        out     0x71, al
        mov     edx, [edx+0x68]
        mov     cl, 0x6B
        call    crumb_w32
.notf:  pop     edx
        pop     ecx
        pop     eax
        popfd
        ret     16
.real:
%endif
        push    dword [esp+16]
        push    dword [esp+16]
        push    dword [esp+16]
        push    dword [esp+16]
        call    mmaf_orig
        test    eax, eax
        js      .ret
        cmp     byte [esp+4], 0         ; already a write fault
%ifdef MPDIRTY
        jne     .dirty
%else
        jne     .ret
%endif
        mov     edx, [esp+8]
        cmp     edx, 0x7FFF0000         ; user addresses
        jb      .cow
%ifdef XP
        cmp     edx, 0xBD000000         ; XP session space (win32k, display drivers): its
        jb      .ret                    ; image pages are copy-on-write too
        cmp     edx, PTE_BASE
        jb      .cow
%endif
        jmp     .ret
.cow:
        mov     ecx, edx
        shr     ecx, 22
        test    byte [PDE_BASE+ecx*4], 1
        jz      .ret
        mov     ecx, edx
        shr     ecx, 12
        mov     ecx, [PTE_BASE+ecx*4]
        test    cl, 1                   ; present
        jz      .ret
        test    cl, 2                   ; already writable
        jnz     .ret
        test    ecx, PTE_COW
        jz      .ret
        push    eax
        push    dword [esp+20]          ; TrapInformation
        push    dword [esp+20]          ; PreviousMode
        push    edx                     ; Address
        push    1                       ; Store
        call    mmaf_orig
        pop     eax                     ; report the original fault's status
.ret:
        ret     16
%ifdef MPDIRTY
; Multiprocessor kernels keep a writable page's hardware R/W bit clear until its first
; write (MM_PTE_WRITE_MASK is the software bit 800h); the write faults and MmAccessFault
; sets R/W and Dirty (42h). A 386 ignores R/W in kernel mode, so a kernel write goes
; through and the CPU sets Dirty alone. Build 5001's MmAccessFault then takes a user
; write fault on that page for a spurious one (writable, already dirty) and returns
; without setting R/W: the write faults forever. Finish its job: set R/W and Dirty and
; flush the TLB (no INVLPG on a 386: reload CR3).
.dirty:
        mov     edx, [esp+8]
        mov     ecx, edx
        shr     ecx, 22
        test    byte [PDE_BASE+ecx*4], 1
        jz      .ret
        shr     edx, 12
        mov     ecx, [PTE_BASE+edx*4]
        and     ecx, 0x803 | PTE_COW    ; valid, R/W, MP write bit, copy-on-write
        cmp     ecx, 0x801              ; valid + software write, not R/W, not CoW
        jne     .ret
        lock or dword [PTE_BASE+edx*4], 0x42
        mov     ecx, cr3
        mov     cr3, ecx
        ret     16
%endif

mmaf_orig:                              ; relocated MmAccessFault prologue (6 bytes)
%ifdef XP
        mov     edi, edi                ; Windows XP: hot-patchable prologue, 5 bytes
        push    ebp
        mov     ebp, esp
        jmp     MMACCESSFAULT+5
%endif
        push    ebp
        mov     ebp, esp
%ifndef MMAF_LOCALS
%define MMAF_LOCALS 0x30                ; NT 4.0; Windows 2000 uses 0x20
%endif
        sub     esp, MMAF_LOCALS
        jmp     MMACCESSFAULT+6

%ifdef CRUMB
crumb_inc:                              ; cl = CMOS index: 16-bit counter += 1 (eax, ecx)
        mov     al, cl
        out     0x70, al
        in      al, 0x71
        inc     al
        mov     ah, al
        mov     al, cl
        out     0x70, al
        mov     al, ah
        out     0x71, al
        test    ah, ah
        jnz     .r
        inc     cl
        mov     al, cl
        out     0x70, al
        in      al, 0x71
        inc     al
        mov     ah, al
        mov     al, cl
        out     0x70, al
        mov     al, ah
        out     0x71, al
.r:     ret
crumb_r32:                              ; cl = first CMOS index -> edx (eax, ecx)
        mov     ch, 4
        add     cl, 3
.l:     shl     edx, 8
        mov     al, cl
        out     0x70, al
        in      al, 0x71
        mov     dl, al
        dec     cl
        dec     ch
        jnz     .l
        ret
crumb_w32:                              ; cl = first CMOS index, edx = value (eax, ecx, edx)
        mov     ch, 4
.l:     mov     al, cl
        out     0x70, al
        mov     al, dl
        out     0x71, al
        shr     edx, 8
        inc     cl
        dec     ch
        jnz     .l
        ret
%endif

%ifdef X87
%include "x87glue.asm"
%endif
