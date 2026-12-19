; x87glue.asm - connects x87core to the device-not-available trap of the Windows XP,
; (with -DW2K) Windows 2000 and (with -DSRV03) Windows Server 2003 kernels.
; Included by emu486.asm when assembled with -DX87.
;
; KiTrap07 tests the thread's Cr0NpxState for CR0.EM ("no coprocessor") and, if set,
; jumps to code that bugchecks with TRAP_CAUSE_UNKNOWN for user-mode code. That jne is
; retargeted here (ORIGIN+15). State on entry: ebp = esp = KTRAP_FRAME, eax = thread,
; ecx = the thread's NPX save area (FNSAVE format, Cr0NpxState at +20Ch), interrupts off.
;
; For 32-bit user-mode code (CS = 1Bh, not V86) the instructions are emulated in place,
; up to 256 in a row, with interrupts enabled. Everything else goes to the original code.
;
; Defines (unrelocated kernel addresses):
;   NPX_ORIG   original no-NPX path            NPX_RAISE  "raise the pending x87 exception"
;   NPX_AV     "raise STATUS_ACCESS_VIOLATION"  DISPATCH0  dispatch eax=status, ebx=address
;   TRAP_EXIT  common trap exit

TF_EAX  equ 0x44
TF_ECX  equ 0x40
TF_EDX  equ 0x3C
TF_EBX  equ 0x5C
TF_EBP  equ 0x60
TF_ESI  equ 0x58
TF_EDI  equ 0x54
TF_EIP  equ 0x68
TF_CS   equ 0x6C
TF_EFL  equ 0x70
TF_ESP  equ 0x74
%ifdef SRV03
KTHREAD_TEB      equ 0x74               ; Windows Server 2003 KTHREAD layout
KTHREAD_NPXSTATE equ 0x4D
%else
KTHREAD_TEB      equ 0x20               ; Windows 2000 and XP
KTHREAD_NPXSTATE equ 0x31
%endif
MAX_RUN equ 256

; KiInitializeContextThread, user thread, no NPX: the kernel leaves the thread's FP save
; area (210h bytes; esi on XP, eax on Windows 2000, edx on Server 2003) uninitialised
; (Server 2003 zeroes it, which is not a valid FNINIT state either). Give it the FNINIT
; state, then do what the original branch did (Cr0NpxState = CR0_EM, NpxState = 8) and
; rejoin at THRINIT_RET. ebx = thread. All other registers are preserved.
%ifdef W2K
%define THR_AREA eax
%elifdef SRV03
%define THR_AREA edx
%else
%define THR_AREA esi
%endif
x87_thrinit:
        push    edi
        push    ecx
        push    eax
        mov     edi, THR_AREA
        push    edi
        xor     eax, eax
        mov     ecx, 0x210/4
        cld
        rep     stosd
        pop     edi
        mov     dword [edi], 0x27F      ; CW: all masked, 53-bit, nearest (the NT default)
        mov     dword [edi+8], 0xFFFF   ; TW: all empty
        mov     dword [edi+0x20C], 4    ; Cr0NpxState = CR0_EM
        pop     eax
        pop     ecx
        pop     edi
        mov     byte [ebx+KTHREAD_NPXSTATE], 8
        jmp     THRINIT_RET

x87_entry:
        test    dword [ebp+TF_EFL], 0x20000     ; V86 mode
        jnz     .orig
        cmp     word [ebp+TF_CS], 0x1B
        je      .user
.orig:  jmp     NPX_ORIG
.user:  cld
        mov     ebx, ecx
        mov     edx, eax
        sub     esp, XS_size
        mov     edi, esp
        xor     eax, eax
        mov     ecx, XS_size / 4
        rep stosd
        mov     [esp+XS.tf], ebp
        mov     [esp+XS.area], ebx
        mov     eax, [edx+KTHREAD_TEB]
        mov     [esp+XS.fsbase], eax
        mov     eax, [ebp+TF_EAX]
        mov     [esp+XS.regs+0*4], eax
        mov     eax, [ebp+TF_ECX]
        mov     [esp+XS.regs+1*4], eax
        mov     eax, [ebp+TF_EDX]
        mov     [esp+XS.regs+2*4], eax
        mov     eax, [ebp+TF_EBX]
        mov     [esp+XS.regs+3*4], eax
        mov     eax, [ebp+TF_ESP]
        mov     [esp+XS.regs+4*4], eax
        mov     eax, [ebp+TF_EBP]
        mov     [esp+XS.regs+5*4], eax
        mov     eax, [ebp+TF_ESI]
        mov     [esp+XS.regs+6*4], eax
        mov     eax, [ebp+TF_EDI]
        mov     [esp+XS.regs+7*4], eax
        mov     eax, [ebp+TF_EIP]
        mov     [esp+XS.eip], eax
        mov     dword [esp+XS.user], 1
        mov     dword [esp+XS.csel], 0x1B
        mov     dword [esp+XS.dsel], 0x23
        call    .here
.here:  pop     eax
        sub     eax, .here - x87_base
        mov     [esp+XS.cbase], eax
        mov     ebp, esp
        ; exception registration: [next, handler, XS]
        push    ebp
        add     eax, x87_seh - x87_base
        push    eax
        push    dword [fs:0]
        mov     [fs:0], esp
        mov     [ebp+XS.sehrec], esp
        sti
.step:  call    x87_step
        test    eax, eax
        jnz     .stop
        mov     edx, [ebp+XS.tf]
        mov     eax, [ebp+XS.eip]
        mov     [edx+TF_EIP], eax
        mov     eax, [ebp+XS.regs]              ; FNSTSW AX
        mov     [edx+TF_EAX], eax
        inc     dword [ebp+XS.count]
        cmp     dword [ebp+XS.count], MAX_RUN
        jb      .step
        jmp     .done
.stop:  cmp     eax, 1
        jne     .exc
        cmp     dword [ebp+XS.count], 0
        jne     .done
        mov     eax, 3                          ; nothing could be executed
.exc:
%ifdef X87_LOG                                  ; diagnostics: CMOS 58h status, 59h op,
        pushfd                                  ; 5Ah modrm, 5Bh-5Eh eip, 5Fh count
        cli
        push    eax
        mov     ah, al
        mov     al, 0x58
        call    .cm
        mov     ah, [ebp+XS.op]
        mov     al, 0x59
        call    .cm
        mov     ah, [ebp+XS.modrm]
        mov     al, 0x5A
        call    .cm
        mov     edx, [ebp+XS.eip]
        cmp     byte [esp], 2                   ; pending exception: CW, SW, FIP instead
        jne     .e0
        mov     edx, [ebp+XS.area]
        mov     ah, [edx]
        mov     al, 0x59
        call    .cm
        mov     ah, [edx+4]
        mov     al, 0x5A
        call    .cm
        mov     edx, [edx+0x0C]
.e0:    mov     al, 0x5B
.e:     mov     ah, dl
        call    .cm
        shr     edx, 8
        inc     al
        cmp     al, 0x5F
        jb      .e
        mov     al, 0x5F
        out     0x70, al
        in      al, 0x71
        inc     al
        jz      .sat
        out     0x71, al
.sat:   pop     eax
        popfd
        jmp     .exc2
.cm:    out     0x70, al
        xchg    al, ah
        out     0x71, al
        xchg    al, ah
        ret
.exc2:
%endif
        mov     ecx, [ebp+XS.sehrec]
        mov     ecx, [ecx]
        mov     [fs:0], ecx
        mov     ecx, [ebp+XS.area]
        mov     ebx, [ebp+XS.eip]
        mov     ebp, [ebp+XS.tf]
        mov     esp, ebp
        cmp     eax, 2
        je      .fpe
        cmp     eax, 5
        je      .av
        mov     eax, 0xC000001D                 ; STATUS_ILLEGAL_INSTRUCTION
        jmp     DISPATCH0
.fpe:   jmp     NPX_RAISE                       ; ecx = area: reads CW/SW/FIP/FDP
.av:    jmp     NPX_AV
.done:  mov     ecx, [ebp+XS.sehrec]
        mov     ecx, [ecx]
        mov     [fs:0], ecx
        mov     ebp, [ebp+XS.tf]
        mov     esp, ebp
        cli
        jmp     TRAP_EXIT

; Exception handler for faults inside x87_step (an unmapped or protected user address):
; x87_step returns 5 (access violation) to the loop above.
x87_seh:
        mov     eax, [esp+4]                    ; EXCEPTION_RECORD
        test    dword [eax+4], 6                ; unwinding
        jnz     .search
        mov     edx, [esp+8]                    ; our registration record
        mov     ebp, [edx+8]                    ; XS
        mov     [fs:0], edx
        mov     esp, [ebp+XS.stepsp]
        mov     eax, 5
        ret                                     ; as if x87_step returned
.search:
        mov     eax, 1                          ; ExceptionContinueSearch
        ret

%include "x87core.asm"
