;===============================================================================
; SECUREZIP.ASM
; SecureZip v1.0  -  text-mode DOS utility for EMU8086
;
; 8086 only. No 186/286/386 instructions:
;   no PUSHA/POPA, no PUSH immediate, no shift/rotate by an immediate
;   greater than 1 (count goes in CL), no MOVZX, no 32-bit registers,
;   no IMUL with an immediate operand.
;
; Build a windowed utility that can, on ANY file type:
;   1 Compress (RLE)   2 Decompress   3 Encrypt   4 Decrypt
;   5 Compress+Encrypt 6 Exit
; Decompress and Decrypt both read the header and undo whatever was applied.
;
; STAGE 1  GUI shell and a binary-safe copy path (header + raw payload)
; STAGE 2  Password hash and rolling XOR inside the flush / read path
; STAGE 3  RLE encoder (carry across blocks) and decoder (state machine)
; STAGE 4  Combined compress-then-encrypt, and decrypt-then-decompress
;
;-------------------------------------------------------------------------------
; Calling convention
;   Arguments are passed in registers. See each procedure header.
;   A boolean result comes back in AL (1 = yes, 0 = no) unless noted.
;   A 16-bit result comes back in AX.
;   CF = 1 means failure; errCode then says why. CF = 0 means success.
;   The callee saves every register it uses, except AX when AX is the
;   result, and except the flags. There are no stack parameters.
;   DS is the data segment for the whole program. Any procedure that
;   points ES at video memory (B800h) restores ES before it returns.
;-------------------------------------------------------------------------------
; Architecture
;   MainLoop draws six buttons and reads the keyboard. If a mouse driver
;   answers INT 33h, clicks are hit-tested against the same button table.
;   Each operation asks for names (and a password when encrypting), then
;   runs one pipeline:
;     read 1024 bytes
;       -> decrypt the block if this is a restore of an encrypted file
;       -> RLE encode, RLE decode, or a plain copy
;       -> EmitByte into a 4096-byte buffer
;     FlushOut, when the buffer passes 3800 bytes or at end of file,
;       encrypts that buffer if we are CREATING an encrypted file,
;       then writes it with INT 21h AH=40h.
;   The 12-byte header is written as a placeholder and patched with
;   INT 21h AH=42h once the flags, hash, extension and size are final.
;===============================================================================

;----- code map ----------------------------------------------------------------
; start calls, in order: InitBtns, SetTextMode, ClearScreen, InitMouse,
; MainLoop, ExitVid.
; MainLoop calls DrawMain, then WaitEvent. A click calls HitBtn, ApplySel
; and RunSel. Enter, and the keys 1 through 6, also call RunSel.
; RunSel calls DoOp, unless the button is Exit.
; DoOp calls DoCreate for compress, encrypt, and compress+encrypt.
; DoOp calls DoRestore for decompress and decrypt.
; DoCreate calls FileDlg, OpenIn, GetSize, then PwdDlg and HashPwd when
; the file is encrypted, then StrEqI, AskOver, CreateOut and DC_Run.
; DoCreate calls FailClean when a step fails.
; DoRestore calls FileDlg, OpenIn, GetSize, RS_Head, RS_Pwd, PrepExt,
; Suggest, FileDlg, StrEqI, AskOver, CreateOut and RS_Run.
; DoRestore calls FailClean when a step fails.
; Sections: GUI library, field editor, dialogs, strings and numbers,
; names and header, DOS file helpers, cipher, output path, RLE,
; pipeline and main logic.
; doEncode   RLE-encode each block while a file is created.
; doEncOut   encrypt that block inside FlushOut.
; doDecode   RLE-decode each block while a file is restored.
; doDecIn    decrypt a block immediately after it is read.
; doLimit    restore must not write past the original size.

;----- macros -----------------------------------------------------------------
; Each macro expands to the instructions it replaces. Machine code is unchanged.

SAVE_AX_BX_CX_DX MACRO
    push ax
    push bx
    push cx
    push dx
ENDM
REST_AX_BX_CX_DX MACRO
    pop dx
    pop cx
    pop bx
    pop ax
ENDM
SAVE_AX_BX_CX_DX_SI MACRO
    push ax
    push bx
    push cx
    push dx
    push si
ENDM
REST_AX_BX_CX_DX_SI MACRO
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
ENDM
SAVE_AX_BX_CX_DX_SI_DI MACRO
    push ax
    push bx
    push cx
    push dx
    push si
    push di
ENDM
REST_AX_BX_CX_DX_SI_DI MACRO
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
ENDM
SAVE_AX_BX_CX_SI_DI MACRO
    push ax
    push bx
    push cx
    push si
    push di
ENDM
REST_AX_BX_CX_SI_DI MACRO
    pop di
    pop si
    pop cx
    pop bx
    pop ax
ENDM
SAVE_AX_BX_SI MACRO
    push ax
    push bx
    push si
ENDM
REST_AX_BX_SI MACRO
    pop si
    pop bx
    pop ax
ENDM
SAVE_AX_CX_DX MACRO
    push ax
    push cx
    push dx
ENDM
REST_AX_CX_DX MACRO
    pop dx
    pop cx
    pop ax
ENDM
SAVE_AX_CX_DX_SI MACRO
    push ax
    push cx
    push dx
    push si
ENDM
REST_AX_CX_DX_SI MACRO
    pop si
    pop dx
    pop cx
    pop ax
ENDM
SAVE_AX_CX_DX_SI_DI MACRO
    push ax
    push cx
    push dx
    push si
    push di
ENDM
REST_AX_CX_DX_SI_DI MACRO
    pop di
    pop si
    pop dx
    pop cx
    pop ax
ENDM
SAVE_AX_CX_SI MACRO
    push ax
    push cx
    push si
ENDM
REST_AX_CX_SI MACRO
    pop si
    pop cx
    pop ax
ENDM
SAVE_AX_SI_DI MACRO
    push ax
    push si
    push di
ENDM
REST_AX_SI_DI MACRO
    pop di
    pop si
    pop ax
ENDM
SAVE_BX_CX_DX_SI_DI MACRO
    push bx
    push cx
    push dx
    push si
    push di
ENDM
REST_BX_CX_DX_SI_DI MACRO
    pop di
    pop si
    pop dx
    pop cx
    pop bx
ENDM
SAVE_BX_CX_SI MACRO
    push bx
    push cx
    push si
ENDM
REST_BX_CX_SI MACRO
    pop si
    pop cx
    pop bx
ENDM
SAVE_BX_SI_DI MACRO
    push bx
    push si
    push di
ENDM
REST_BX_SI_DI MACRO
    pop di
    pop si
    pop bx
ENDM
RET_CF MACRO
    LOCAL cf_set
    cmp cfTmp, 1
    je cf_set
    clc
    ret
cf_set:
    stc
    ret
ENDM
; FAR_IF_E dest = jump to dest if equal, even when dest is more than 127 bytes away.
FAR_IF_E MACRO dest
    LOCAL skip
    jne skip
    jmp dest
skip:
ENDM
FAR_IF_NE MACRO dest
    LOCAL skip
    je skip
    jmp dest
skip:
ENDM
FAR_IF_B MACRO dest
    LOCAL skip
    jae skip
    jmp dest
skip:
ENDM
FAR_IF_AE MACRO dest
    LOCAL skip
    jb skip
    jmp dest
skip:
ENDM
FAR_IF_A MACRO dest
    LOCAL skip
    jbe skip
    jmp dest
skip:
ENDM
FAR_IF_Z MACRO dest
    LOCAL skip
    jnz skip
    jmp dest
skip:
ENDM
FAR_IF_NZ MACRO dest
    LOCAL skip
    jz skip
    jmp dest
skip:
ENDM
FAR_IF_C MACRO dest
    LOCAL skip
    jnc skip
    jmp dest
skip:
ENDM
PRINT_AT MACRO msg, col, row, attr
    lea si, msg
    mov dl, col
    mov dh, row
    mov ah, attr
    call PrintAt
ENDM

.model small
.stack 200h

;----- colour theme -----------------------------------------------------------
COL_DESK    EQU 17h             ; white on blue  (desktop)
COL_WIN     EQU 1Fh             ; bright white on blue (window body)
COL_BORD    EQU 1Fh             ; bright white on blue (frame)
COL_TITL    EQU 6Fh             ; bright white on yellow (title bar)
COL_BTN     EQU 70h             ; black on light grey (button)
COL_BSEL    EQU 2Fh             ; bright white on green (selected button)
COL_ERR     EQU 1Ch             ; light red on blue (error text)
COL_ERRT    EQU 4Fh             ; bright white on red (error title)
COL_FLD     EQU 0Fh             ; bright white on black (input field)
COL_CUR     EQU 70h             ; black on white (caret)
COL_STAT    EQU 71h             ; blue on white (status bar)
COL_WARN    EQU 1Eh             ; yellow on blue
COL_GOOD    EQU 1Ah             ; light green on blue
COL_BARF    EQU 2Fh             ; filled progress cell
COL_BARE    EQU 17h             ; empty progress cell

;----- frame geometry ---------------------------------------------------------
SCR_COLS    EQU 80
SCR_ROWS    EQU 25
VID_SEG     EQU 0B800h
ST_ROW      EQU 24

MN_C        EQU 2
MN_R        EQU 1
MN_W        EQU 76
MN_H        EQU 22

DG_C        EQU 8               ; one dialog rectangle for every popup,
DG_R        EQU 4               ; so a later dialog covers the earlier one
DG_W        EQU 64
DG_H        EQU 17

FD_FX       EQU 12              ; file-name field
FD_IR       EQU 8
FD_OR       EQU 11
FLD_W       EQU 46

BTN_OX      EQU 18              ; OK / Yes
BTN_OW      EQU 12
BTN_CX      EQU 38              ; Cancel / No
BTN_CW      EQU 14
BTN_RY      EQU 16

PW_FX       EQU 14
PW_R1       EQU 9
PW_R2       EQU 12
PWD_MAX     EQU 15

BAR_C       EQU 13
BAR_R       EQU 13
BAR_W       EQU 36
PCT_C       EQU 52
PCT_R       EQU 13

MB_TX       EQU 12              ; message-box text column
MB_TY       EQU 9               ; message-box text row
MB_TW       EQU 52              ; message-box text width
MB_OKC      EQU 26              ; single OK button column
MB_OKW      EQU 12              ; single OK button width
RS_TX       EQU 11              ; result-dialog text column
RS_R1       EQU 7               ; result-dialog text rows
RS_R2       EQU 8
RS_R3       EQU 9
RS_R4       EQU 10
RS_R5       EQU 11
RS_R6       EQU 13
PG_TX       EQU 12              ; progress-dialog text column
PG_R1       EQU 8               ; action line
PG_R2       EQU 10              ; wait line

;----- file format ------------------------------------------------------------
HDR_LEN     EQU 12
MAGIC_S     EQU 'S'
MAGIC_Z     EQU 'Z'
FLAG_RLE    EQU 1               ; bit 0 compressed
FLAG_ENC    EQU 2               ; bit 1 encrypted
HASH_INIT   EQU 5A3Ch
HASH_ADD    EQU 1F3Dh

IN_SZ       EQU 1024
OUT_SZ      EQU 4096
OUT_LIM     EQU 3800            ; flush once the buffer pointer passes this
NAME_LEN    EQU 64
INV_HND     EQU 0FFFFh

RLE_MARK    EQU 0DBh
RLE_MIN     EQU 4               ; shorter non-marker runs are stored raw

;----- operations, keys, errors ----------------------------------------------
OP_COMP     EQU 1
OP_DECOMP   EQU 2
OP_ENC      EQU 3
OP_DEC      EQU 4
OP_BOTH     EQU 5
OP_EXIT     EQU 6

FD_BOTH     EQU 0
FD_IN       EQU 1
FD_OUT      EQU 2

MB_INFO     EQU 0
MB_ERR      EQU 1
MB_ASK      EQU 2

EV_KEY      EQU 1
EV_CLICK    EQU 2

ACT_ENTER   EQU 1
ACT_ESC     EQU 2
ACT_TAB     EQU 3
ACT_UP      EQU 4
ACT_DOWN    EQU 5
ACT_CLICK   EQU 6

KEY_ENTER   EQU 0Dh
KEY_ESC     EQU 1Bh
KEY_TAB     EQU 09h
KEY_BS      EQU 08h

SCAN_UP     EQU 48h
SCAN_DN     EQU 50h
SCAN_LT     EQU 4Bh
SCAN_RT     EQU 4Dh
SCAN_DEL    EQU 53h
SCAN_STAB   EQU 0Fh

BTN_N       EQU 6
BTN_Z       EQU 4               ; bytes per button-geometry record

ERR_CANCEL  EQU 1
ERR_NOTFND  EQU 2
ERR_PATH    EQU 3
ERR_DENY    EQU 5
ERR_NOCRT   EQU 6
ERR_SAME    EQU 7
ERR_READ    EQU 8
ERR_WRITE   EQU 9
ERR_MAGIC   EQU 10
ERR_SMALL   EQU 11
ERR_DMG     EQU 12
ERR_DOS     EQU 13

; box-drawing glyphs
D_TL        EQU 0C9h
D_TR        EQU 0BBh
D_BL        EQU 0C8h
D_BR        EQU 0BCh
D_H         EQU 0CDh
D_V         EQU 0BAh
S_TL        EQU 0DAh
S_TR        EQU 0BFh
S_BL        EQU 0C0h
S_BR        EQU 0D9h
S_H         EQU 0C4h
S_V         EQU 0B3h
BAR_ON      EQU 0DBh
BAR_OFF     EQU 0B0h

;===============================================================================
.data
;----- button geometry: row, col, width, id. Text pointers filled at startup -
btnRC       db 7,  8, 28, 1
            db 7, 42, 28, 2
            db 11, 8, 28, 3
            db 11,42, 28, 4
            db 15, 8, 28, 5
            db 15,42, 28, 6
btnTx       dw 6 dup(0)

bCmp        db "1  Compress", 0
bDec        db "2  Decompress", 0
bEnc        db "3  Encrypt", 0
bDcr        db "4  Decrypt", 0
bBth        db "5  Compress+Encrypt", 0
bExt        db "6  Exit", 0
bOK         db "OK", 0
bYes        db "Yes", 0
bNo         db "No", 0
bCan        db "Cancel", 0

tMain       db " SecureZip v1.0 ", 0
tSub        db "Choose an operation", 0
tHelp       db "Arrows/Tab move   Enter run   Esc exit   keys 1-6   mouse click", 0
tStatP      db "Status:", 0
tComp       db " Compress ", 0
tDecomp     db " Decompress ", 0
tEncT       db " Encrypt ", 0
tDecT       db " Decrypt ", 0
tBoth       db " Compress + Encrypt ", 0
tRest       db " Open SecureZip file ", 0
tOut        db " Output file ", 0
tPwd        db " Password ", 0
tWork       db " Working ", 0
tResult     db " Result ", 0
tInfo       db " SecureZip ", 0
tError      db " Error ", 0
tAsk        db " Confirm ", 0

mReady      db "Ready", 0
mKey        db "Ready (keyboard only)", 0
mWork       db "Working...", 0
mNotFnd     db "Input file not found.", 0
mPath       db "Path not found.", 0
mNoCrt      db "Cannot create the output file.", 0
mSame       db "Input and output names are the same.", 0
mDeny       db "Access denied.", 0
mRead       db "Error reading the input file.", 0
mDisk       db "Disk full or write error.", 0
mMagic      db "Not a SecureZip file.", 0
mSmall      db "File is too small to be a SecureZip file.", 0
mDmg        db "File is damaged.", 0
mDos        db "DOS file error.", 0
mEmpty      db 0
mNoIn       db "Enter an input file name.", 0
mNoOut      db "Enter an output file name.", 0
mBadPw      db "Wrong password.", 0
mPwStop     db "Wrong password. Decrypt cancelled.", 0
mMis        db "Passwords do not match.", 0
mShort      db "Password must be 1 to 15 characters.", 0
mOver       db "Output file exists. Overwrite?", 0
mSucc       db "Success", 0
mFail       db "Failed", 0
mNA         db "Percent: n/a", 0
mWarn       db "Warning: compressed output is larger.", 0
mActC       db "Compressed", 0
mActE       db "Encrypted", 0
mActB       db "Compressed and encrypted", 0
mActD       db "Decompressed", 0
mActU       db "Decrypted", 0
mActBR      db "Decrypted and decompressed", 0
mActX       db "Restored", 0
mWait       db "Please wait...", 0

pStat       db "Status: ", 0
pAct        db "Action: ", 0
pOrig       db "Original size: ", 0
pOutSz      db "Output size: ", 0
pSaved      db "Saved ", 0
pGrew       db "Grew ", 0
pPct        db "%", 0
pInLab      db "Input file:", 0
pOutLab     db "Output file:", 0
pPwLab      db "Password (1-15):", 0
pPw2Lab     db "Confirm password:", 0
pHintIn     db "Output name is chosen after the header is read.", 0
pHintOut    db "Edit the output name, then press Enter.", 0

eSZP        db "SZP", 0
eENC        db "ENC", 0

;----- program state ----------------------------------------------------------
inHandle    dw INV_HND
outHandle   dw INV_HND
outMade     db 0
errCode     db 0
cfTmp       db 0
retAL       db 0
curOp       db 0
wantExit    db 0
selIdx      db 0

doEncode    db 0                ; STAGE 3: RLE encode while creating
doEncOut    db 0                ; STAGE 2: encrypt inside FlushOut
doDecode    db 0                ; STAGE 3: RLE decode while restoring
doDecIn     db 0                ; STAGE 2: decrypt a block just read
doLimit     db 0                ; restore must not write past original size

hdrFlags    db 0
tries       db 0
cmpRes      db 0

origLo      dw 0                ; original file size (header, or input size)
origHi      dw 0
fileLo      dw 0                ; size of the file we are reading
fileHi      dw 0
outLo       dw 0                ; bytes written to the output file
outHi       dw 0
procLo      dw 0                ; input bytes consumed (progress)
procHi      dw 0
inLen       dw 0
outPos      dw 0
wCnt        dw 0

; STAGE 3 encoder carry AND decoder state. Both survive from block to block.
encCnt      db 0
encByt      db 0
decSta      db 0                ; 0 normal, 1 need count, 2 need data byte
decCnt      db 0
decByt      db 0

; STAGE 2 cipher state. Reset at the start of each file, kept across blocks.
keyIdx      db 0
posByte     db 0
pwdLen      db 0
pwdHash     dw 0
password    db 16 dup(0)
pwd2        db 16 dup(0)

inName      db NAME_LEN dup(0)
outName     db NAME_LEN dup(0)
outLen      dw 0
outTouch    db 0
namePtr     dw 0
nameEnd     dw 0
dotF        db 0
dotP        dw 0
baseE       dw 0
baseN       db 0
sgKind      db 0
extWrk      db 4 dup(0)

hdrBuf      db HDR_LEN dup(0)

mouseOn     db 0
mouseDn     db 0
mouseCol    db 0
mouseRow    db 0
msHide      dw 0
pmBtn       dw 0
pmHit       db 0

stTxt       dw 0
stIdle      dw 0
actPtr      dw 0
fdMode      db 0
fdFocus     db 0
fdTitle     dw 0
pwdMode     db 0
dgRes       db 0

fldLen      db 0
fldPos      db 0
fldChg      db 0
fPtr        dw 0
fCol        db 0
fRow        db 0
fMax        db 0
fMask       db 0
fNoCur      db 0
fldTmp      db 48 dup(0)

mbType      db 0
mbPtr       dw 0
mbFocus     db 0
mbRes       db 0

pbPct       dw 0
pbFill      dw 0
pbD1        db 0
pbD2        db 0
pbD3        db 0

; box / fill scratch (each owner is documented at the procedure)
bxL         db 0
bxT         db 0
bxW         db 0
bxH         db 0
chTL        db 0
chTR        db 0
chBL        db 0
chBR        db 0
chHH        db 0
chVV        db 0
frChr       db 0
frAtr       db 0
frCol       db 0
frRow       db 0
frWid       db 0
frHgt       db 0
frCnt       db 0

pNumLo      dw 0
pNumHi      dw 0
pDenLo      dw 0
pDenHi      dw 0

ln1         db 64 dup(0)
ln2         db 64 dup(0)
ln3         db 64 dup(0)
ln4         db 64 dup(0)
ln5         db 64 dup(0)
ln6         db 64 dup(0)
numTxt      db 12 dup(0)

inBuf       db IN_SZ dup(0)
outBuf      db OUT_SZ dup(0)

;===============================================================================
.code
start:
    mov ax, @data
    mov ds, ax
    mov es, ax
    cld
    mov inHandle, INV_HND
    mov outHandle, INV_HND
    call InitBtns
    call SetTextMode
    call ClearScreen
    call InitMouse
    lea ax, mReady
    cmp mouseOn, 1
    je st_m
    lea ax, mKey
st_m:
    mov stIdle, ax
    mov stTxt, ax
    call MainLoop
    call ExitVid
    mov ax, 4C00h
    int 21h

;-------------------------------------------------------------------------------
; InitBtns
; Purpose: fill the button text-pointer table (avoids offset fixups in data).
; Inputs:  none
; Outputs: btnTx
; Changes: AX
;-------------------------------------------------------------------------------
InitBtns proc
    push ax
    lea ax, bCmp
    mov word ptr btnTx, ax
    lea ax, bDec
    mov word ptr btnTx+2, ax
    lea ax, bEnc
    mov word ptr btnTx+4, ax
    lea ax, bDcr
    mov word ptr btnTx+6, ax
    lea ax, bBth
    mov word ptr btnTx+8, ax
    lea ax, bExt
    mov word ptr btnTx+10, ax
    pop ax
    ret
InitBtns endp

;===============================================================================
; GUI LIBRARY
;===============================================================================

;-------------------------------------------------------------------------------
; SetTextMode
; Purpose: 80x25 colour text, cursor hidden.
; Inputs:  none
; Outputs: video mode 3
; Changes: AX, CX
;-------------------------------------------------------------------------------
SetTextMode proc
    push ax
    push cx
    mov ah, 0
    mov al, 3
    int 10h
    mov ah, 1
    mov cx, 2000h               ; bit 5 of CH hides the hardware cursor
    int 10h
    mov ax, ds
    mov es, ax
    pop cx
    pop ax
    ret
SetTextMode endp

;-------------------------------------------------------------------------------
; ExitVid
; Purpose: back to a normal 80x25 screen with a visible cursor.
; Inputs:  none
; Outputs: none
; Changes: AX, CX
;-------------------------------------------------------------------------------
ExitVid proc
    push ax
    push cx
    cmp mouseOn, 1
    jne ev_m
    mov ax, 2                   ; hide mouse before the mode change
    int 33h
ev_m:
    mov ah, 0
    mov al, 3
    int 10h
    mov ah, 1
    mov cx, 0607h
    int 10h
    pop cx
    pop ax
    ret
ExitVid endp

;-------------------------------------------------------------------------------
; PutCharAt
; Purpose: write one character and attribute straight to B800h.
; Inputs:  AL = char, AH = attribute, DL = column, DH = row
; Outputs: none
; Changes: flags. All general registers are preserved.
;-------------------------------------------------------------------------------
PutCharAt proc
    push ax
    push bx
    push cx
    push dx
    push di
    push es
    cmp dh, SCR_ROWS
    jae pc_out
    cmp dl, SCR_COLS
    jae pc_out
    mov bl, al                  ; hold the glyph across the multiply
    mov bh, ah
    mov al, dh
    xor ah, ah
    mov cl, SCR_COLS
    mul cl                      ; AX = row * 80
    mov cl, dl
    xor ch, ch
    add ax, cx
    shl ax, 1                   ; two bytes per cell
    mov di, ax
    mov ax, VID_SEG
    mov es, ax
    mov al, bl
    mov ah, bh
    mov es:[di], ax
pc_out:
    pop es
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret
PutCharAt endp

;-------------------------------------------------------------------------------
; PrintLim
; Purpose: print an ASCIIZ string, at most CL characters, stopping at column 80.
; Inputs:  SI = string, DL = col, DH = row, AH = attribute, CL = max chars
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
PrintLim proc
    SAVE_AX_CX_DX_SI
pl_l:
    cmp cl, 0
    je pl_x
    cmp dl, SCR_COLS
    jae pl_x
    mov al, [si]
    or al, al
    jz pl_x
    call PutCharAt
    inc si
    inc dl
    dec cl
    jmp pl_l
pl_x:
    REST_AX_CX_DX_SI
    ret
PrintLim endp

;-------------------------------------------------------------------------------
; PrintAt
; Purpose: print an ASCIIZ string. Stops at the end of the screen.
; Inputs:  SI = string, DL = col, DH = row, AH = attribute
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
PrintAt proc
    push cx
    mov cl, 200
    call PrintLim
    pop cx
    ret
PrintAt endp

;-------------------------------------------------------------------------------
; CenterTxt
; Purpose: centre an ASCIIZ string in a field of CL columns.
; Inputs:  SI = string, DL = col, DH = row, CL = width, AH = attribute
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
CenterTxt proc
    SAVE_AX_BX_CX_DX_SI
    mov frAtr, ah
    mov frCol, dl
    mov frRow, dh
    mov frWid, cl
    call StrLen
    mov bx, ax                  ; length
    mov al, frWid
    xor ah, ah
    cmp bx, ax
    jb ct_pad
    mov dl, frCol
    mov dh, frRow
    mov ah, frAtr
    mov cl, frWid
    call PrintLim
    jmp ct_x
ct_pad:
    sub ax, bx
    shr ax, 1                   ; left padding (shift by 1 is legal)
    add al, frCol
    mov dl, al
    mov dh, frRow
    mov ah, frAtr
    call PrintAt
ct_x:
    REST_AX_BX_CX_DX_SI
    ret
CenterTxt endp

;-------------------------------------------------------------------------------
; FillRect
; Purpose: fill a rectangle with one character and attribute.
; Inputs:  DL = col, DH = row, CL = width, CH = height, AL = char, AH = attr
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
FillRect proc
    SAVE_AX_BX_CX_DX
    mov frChr, al
    mov frAtr, ah
    mov frCol, dl
    mov frRow, dh
    mov frWid, cl
    mov frHgt, ch
    cmp frWid, 0
    jne fr_h
    jmp fr_dn
fr_h:
    cmp frHgt, 0
    jne fr_sp
    jmp fr_dn
fr_sp:
    cmp frChr, ' '
    jne fr_row
    cmp frCol, SCR_COLS
    jb fr_c1
    jmp fr_dn
fr_c1:
    cmp frRow, SCR_ROWS
    jb fr_c2
    jmp fr_dn
fr_c2:
    mov al, frCol
    add al, frWid
    jc fr_rc
    dec al
    cmp al, SCR_COLS
    jb fr_rs
fr_rc:
    mov al, SCR_COLS
    dec al
fr_rs:
    mov frCnt, al
    mov al, frRow
    add al, frHgt
    jc fr_bc
    dec al
    cmp al, SCR_ROWS
    jb fr_bs
fr_bc:
    mov al, SCR_ROWS
    dec al
fr_bs:
    mov dh, al
    mov dl, frCnt
    mov ch, frRow
    mov cl, frCol
    mov bh, frAtr
    mov ah, 06h
    xor al, al
    push ds
    push es
    int 10h
    pop es
    pop ds
    jmp fr_dn
fr_row:
    cmp frHgt, 0
    je fr_dn
    mov al, frWid
    mov frCnt, al
    mov dl, frCol
    mov dh, frRow
fr_col:
    cmp frCnt, 0
    je fr_nr
    mov al, frChr
    mov ah, frAtr
    call PutCharAt
    inc dl
    dec frCnt
    jmp fr_col
fr_nr:
    inc frRow
    dec frHgt
    jmp fr_row
fr_dn:
    REST_AX_BX_CX_DX
    ret
FillRect endp

;-------------------------------------------------------------------------------
; ClearScreen
; Purpose: paint the desktop colour over the whole 80x25 screen.
; Inputs:  none
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
ClearScreen proc
    SAVE_AX_CX_DX
    mov dl, 0
    mov dh, 0
    mov cl, SCR_COLS
    mov ch, SCR_ROWS
    mov al, ' '
    mov ah, COL_DESK
    call FillRect
    REST_AX_CX_DX
    ret
ClearScreen endp

;-------------------------------------------------------------------------------
; DrawBox
; Purpose: opaque framed rectangle. AL = 0 single border, AL = 1 double.
; Inputs:  DL = left, DH = top, CL = width, CH = height (both include the frame)
; Outputs: bxL/bxT/bxW/bxH set for DrawWindow
; Changes: flags
;-------------------------------------------------------------------------------
DrawBox proc
    SAVE_AX_CX_DX
    mov bxL, dl
    mov bxT, dh
    mov bxW, cl
    mov bxH, ch
    cmp al, 0
    jne db_d
    mov chTL, S_TL
    mov chTR, S_TR
    mov chBL, S_BL
    mov chBR, S_BR
    mov chHH, S_H
    mov chVV, S_V
    jmp db_f
db_d:
    mov chTL, D_TL
    mov chTR, D_TR
    mov chBL, D_BL
    mov chBR, D_BR
    mov chHH, D_H
    mov chVV, D_V
db_f:
    mov al, ' '
    mov ah, COL_WIN
    call FillRect               ; DL/DH/CL/CH still the caller's rectangle
    ; top edge
    mov dl, bxL
    mov dh, bxT
    mov al, chTL
    mov ah, COL_BORD
    call PutCharAt
    mov dl, bxL
    inc dl
    mov cl, bxW
    cmp cl, 2
    jbe db_tr
    sub cl, 2
    xor ch, ch
    push bx
    push cx
    mov ah, 02h
    xor bh, bh
    push ds
    push es
    int 10h
    pop es
    pop ds
    pop cx
    mov al, chHH
    mov bl, COL_BORD
    xor bh, bh
    mov ah, 09h
    push ds
    push es
    int 10h
    pop es
    pop ds
    pop bx
db_tr:
    mov dl, bxL
    mov al, bxW
    dec al
    add dl, al
    mov dh, bxT
    mov al, chTR
    mov ah, COL_BORD
    call PutCharAt
    ; vertical edges
    mov dh, bxT
    inc dh
    mov cl, bxH
    cmp cl, 2
    jbe db_bot
    sub cl, 2
db_m:
    cmp cl, 0
    je db_bot
    mov dl, bxL
    mov al, chVV
    mov ah, COL_BORD
    call PutCharAt
    mov dl, bxL
    mov al, bxW
    dec al
    add dl, al
    mov al, chVV
    mov ah, COL_BORD
    call PutCharAt
    inc dh
    dec cl
    jmp db_m
db_bot:
    mov dl, bxL
    mov dh, bxT
    mov al, bxH
    dec al
    add dh, al
    mov al, chBL
    mov ah, COL_BORD
    call PutCharAt
    mov dl, bxL
    inc dl
    mov cl, bxW
    cmp cl, 2
    jbe db_br
    sub cl, 2
    xor ch, ch
    push bx
    push cx
    mov ah, 02h
    xor bh, bh
    push ds
    push es
    int 10h
    pop es
    pop ds
    pop cx
    mov al, chHH
    mov bl, COL_BORD
    xor bh, bh
    mov ah, 09h
    push ds
    push es
    int 10h
    pop es
    pop ds
    pop bx
db_br:
    mov dl, bxL
    mov al, bxW
    dec al
    add dl, al
    mov dh, bxT
    mov al, bxH
    dec al
    add dh, al
    mov al, chBR
    mov ah, COL_BORD
    call PutCharAt
    REST_AX_CX_DX
    ret
DrawBox endp

;-------------------------------------------------------------------------------
; DrawWindow
; Purpose: double or single frame and a yellow title bar.
; Inputs:  DL col, DH row, CL width, CH height, SI title, AL style (1 = double)
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawWindow proc
    SAVE_AX_CX_DX_SI
    call DrawBox
    mov dl, bxL
    inc dl
    mov dh, bxT
    inc dh
    mov cl, bxW
    sub cl, 2
    mov ch, 1
    mov al, ' '
    mov ah, COL_TITL
    call FillRect
    mov dl, bxL
    inc dl
    mov dh, bxT
    inc dh
    mov cl, bxW
    sub cl, 2
    mov ah, COL_TITL
    call CenterTxt
    REST_AX_CX_DX_SI
    ret
DrawWindow endp

;-------------------------------------------------------------------------------
; DrawButton
; Purpose: one button. AL = 1 paints the green selected style.
; Inputs:  DL col, DH row, CL width, SI label, AL selected
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawButton proc
    SAVE_AX_BX_CX_DX_SI
    mov bl, al
    mov bh, COL_BTN
    cmp bl, 1
    jne dbt_a
    mov bh, COL_BSEL
dbt_a:
    mov al, ' '
    mov ah, bh
    mov ch, 1
    call FillRect
    mov ah, bh
    call CenterTxt
    REST_AX_BX_CX_DX_SI
    ret
DrawButton endp

;-------------------------------------------------------------------------------
; DrawStatus
; Purpose: paint the bottom status line from stTxt.
; Inputs:  stTxt
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawStatus proc
    SAVE_AX_CX_DX_SI
    mov dl, 0
    mov dh, ST_ROW
    mov cl, SCR_COLS
    mov ch, 1
    mov al, ' '
    mov ah, COL_STAT
    call FillRect
    PRINT_AT tStatP, 1, ST_ROW, COL_STAT
    mov si, stTxt
    mov dl, 10
    mov dh, ST_ROW
    mov ah, COL_STAT
    call PrintAt
    REST_AX_CX_DX_SI
    ret
DrawStatus endp

;-------------------------------------------------------------------------------
; DrawOne
; Purpose: draw main-menu button number AL (0..5). Selected if it equals selIdx.
; Inputs:  AL = index
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawOne proc
    SAVE_AX_BX_CX_DX_SI_DI
    mov bl, al
    xor bh, bh
    mov al, BTN_Z
    mul bl                      ; AX = index * 4
    lea si, btnRC
    add si, ax
    mov dh, [si]
    mov dl, [si+1]
    mov cl, [si+2]
    mov al, bl
    xor ah, ah
    shl ax, 1                   ; index * 2
    lea di, btnTx
    add di, ax
    mov si, [di]
    mov al, 0
    cmp bl, selIdx
    jne dro_n
    mov al, 1
dro_n:
    call DrawButton
    REST_AX_BX_CX_DX_SI_DI
    ret
DrawOne endp

;-------------------------------------------------------------------------------
; DrawBtns
; Purpose: draw all six main-menu buttons.
; Inputs:  selIdx
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawBtns proc
    push ax
    mov al, 0
dbn_l:
    call DrawOne
    inc al
    cmp al, BTN_N
    jb dbn_l
    pop ax
    ret
DrawBtns endp

;-------------------------------------------------------------------------------
; DrawMain
; Purpose: full main window. Used at startup and after every dialog.
; Inputs:  selIdx, stIdle
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawMain proc
    SAVE_AX_CX_DX_SI
    call HideMouse
    mov dl, MN_C
    mov dh, MN_R
    mov cl, MN_W
    mov ch, MN_H
    mov al, 1
    lea si, tMain
    call DrawWindow
    lea si, tSub
    mov dl, MN_C
    add dl, 2
    mov dh, 4
    mov cl, MN_W
    sub cl, 4
    mov ah, COL_WIN
    call CenterTxt
    call DrawBtns
    PRINT_AT tHelp, 4, 19, COL_WIN
    mov ax, stIdle
    mov stTxt, ax
    call DrawStatus
    call ShowMouse
    REST_AX_CX_DX_SI
    ret
DrawMain endp

;-------------------------------------------------------------------------------
; HideMouse / ShowMouse
; Purpose: nestable mouse-cursor hide so direct video writes stay clean.
; Inputs:  mouseOn, msHide
; Outputs: msHide
; Changes: flags
;-------------------------------------------------------------------------------
HideMouse proc
    push ax
    inc msHide
    cmp mouseOn, 1
    jne hm_x
    cmp msHide, 1
    jne hm_x
    mov ax, 2
    int 33h
hm_x:
    pop ax
    ret
HideMouse endp

;-------------------------------------------------------------------------------
; ShowMouse
; Purpose: show the cursor when the nested hide count returns to zero.
; Inputs:  mouseOn, msHide
; Outputs: msHide
; Changes: flags
;-------------------------------------------------------------------------------
ShowMouse proc
    push ax
    cmp msHide, 0
    je sm_x
    dec msHide
    cmp mouseOn, 1
    jne sm_x
    cmp msHide, 0
    jne sm_x
    mov ax, 1
    int 33h
sm_x:
    pop ax
    ret
ShowMouse endp

;-------------------------------------------------------------------------------
; InitMouse
; Purpose: install INT 33h only when a real handler is present.
;          A null vector is left alone so EMU8086 does not crash.
; Inputs:  none
; Outputs: mouseOn = 1 if a driver answered, else 0
; Changes: flags
;-------------------------------------------------------------------------------
InitMouse proc
    push ax
    push bx
    push es
    xor ax, ax
    mov es, ax
    mov ax, es:[00CCh]          ; INT 33h vector offset
    mov bx, es:[00CEh]          ; segment
    or ax, bx
    jz im_no
    xor ax, ax
    int 33h
    cmp ax, 0
    je im_no
    mov mouseOn, 1
    mov ax, 1
    int 33h
    jmp im_x
im_no:
    mov mouseOn, 0
im_x:
    pop es
    pop bx
    pop ax
    ret
InitMouse endp

;-------------------------------------------------------------------------------
; PollMouse
; Purpose: report a new left-button click. Held buttons do not repeat.
; Inputs:  none
; Outputs: CF = 1 on a new click; mouseCol, mouseRow are text cells (pixel/8)
; Changes: flags
;-------------------------------------------------------------------------------
PollMouse proc
    push ax
    push bx
    push cx
    push dx
    push es
    mov pmHit, 0
    cmp mouseOn, 1
    jne pm_x
    mov ax, 3
    int 33h
    mov pmBtn, bx
    mov ax, cx
    mov cl, 3
    shr ax, cl                  ; pixel x / 8
    mov mouseCol, al
    mov ax, dx
    mov cl, 3
    shr ax, cl
    mov mouseRow, al
    mov ax, pmBtn
    and ax, 1
    jz pm_up
    cmp mouseDn, 1
    je pm_x                     ; still held: not a new click
    mov mouseDn, 1
    mov pmHit, 1
    jmp pm_x
pm_up:
    mov mouseDn, 0
pm_x:
    pop es
    pop dx
    pop cx
    pop bx
    pop ax
    cmp pmHit, 1
    je pm_y
    clc
    ret
pm_y:
    stc
    ret
PollMouse endp

;-------------------------------------------------------------------------------
; WaitEvent
; Purpose: wait until a key is pressed or the mouse is clicked.
; Inputs:  none
; Outputs: AX = EV_KEY and BX = BIOS key (AL ascii, AH scan),
;          or AX = EV_CLICK and mouseCol/mouseRow set
; Changes: AX, BX, flags
;-------------------------------------------------------------------------------
WaitEvent proc
    push cx
    push dx
    cmp mouseOn, 1
    je we_l
    mov ah, 0
    int 16h
    mov bx, ax
    mov ax, EV_KEY
    jmp we_x
we_l:
    call PollMouse
    jnc we_k
    mov ax, EV_CLICK
    jmp we_x
we_k:
    mov ah, 1
    int 16h
    jz we_l
    mov ah, 0
    int 16h
    mov bx, ax
    mov ax, EV_KEY
we_x:
    pop dx
    pop cx
    ret
WaitEvent endp

;-------------------------------------------------------------------------------
; HitBox
; Purpose: test the last click against a one-or-more-row rectangle.
; Inputs:  DL col, DH row, CL width, CH height, mouseCol, mouseRow
; Outputs: AL = 1 if the click is inside
; Changes: AX, flags. DL and DH are not preserved.
;-------------------------------------------------------------------------------
HitBox proc
    push bx
    mov al, 0
    mov bl, mouseRow
    cmp bl, dh
    jb hb_n
    add dh, ch
    cmp bl, dh
    jae hb_n
    mov bl, mouseCol
    cmp bl, dl
    jb hb_n
    add dl, cl
    cmp bl, dl
    jae hb_n
    mov al, 1
hb_n:
    pop bx
    ret
HitBox endp

;-------------------------------------------------------------------------------
; HitBtn
; Purpose: hit-test the six main buttons.
; Inputs:  mouseCol, mouseRow
; Outputs: CF = 1 and AL = index if a button was hit
; Changes: AX, flags
;-------------------------------------------------------------------------------
HitBtn proc
    SAVE_BX_CX_SI
    mov cfTmp, 0
    mov retAL, 0
    lea si, btnRC
    mov cx, BTN_N
    mov bl, 0
hbn_l:
    mov al, mouseRow
    cmp al, [si]
    jne hbn_n
    mov al, mouseCol
    cmp al, [si+1]
    jb hbn_n
    mov ah, [si+1]
    add ah, [si+2]
    cmp al, ah
    jae hbn_n
    mov retAL, bl
    mov cfTmp, 1
    jmp hbn_x
hbn_n:
    add si, BTN_Z
    inc bl
    dec cx
    jnz hbn_l
hbn_x:
    REST_BX_CX_SI
    mov al, retAL
    RET_CF
HitBtn endp

;===============================================================================
; FIELD EDITOR  (InputBox)
;===============================================================================

;-------------------------------------------------------------------------------
; DrawField
; Purpose: redraw the active single-line field, with a caret if fNoCur = 0.
; Inputs:  fPtr, fCol, fRow, fMax, fMask, fldLen, fldPos, fNoCur
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawField proc
    SAVE_AX_BX_CX_DX_SI
    xor cl, cl
df_b:
    cmp cl, fMax
    jae df_w
    mov al, ' '
    cmp cl, fldLen
    jae df_st
    mov si, fPtr
    mov bl, cl
    xor bh, bh
    add si, bx
    mov al, [si]
    cmp fMask, 0
    je df_st
    mov al, '*'
df_st:
    lea si, fldTmp
    mov bl, cl
    xor bh, bh
    add si, bx
    mov [si], al
    inc cl
    jmp df_b
df_w:
    push bp
    push es
    push ds
    mov ax, ds
    mov es, ax
    lea bp, fldTmp
    mov ah, 13h
    xor al, al
    xor bh, bh
    mov bl, COL_FLD
    mov cl, fMax
    xor ch, ch
    mov dh, fRow
    mov dl, fCol
    int 10h
    pop ds
    pop es
    pop bp
    cmp fNoCur, 0
    jne dfx
    mov bl, fldPos
    xor bh, bh
    cmp bl, fMax
    jb df_c
    mov bl, fMax
    dec bl
df_c:
    cmp bl, fMax
    jae dfx
    lea si, fldTmp
    add si, bx
    mov al, [si]
    mov ah, COL_CUR
    mov dl, fCol
    add dl, bl
    mov dh, fRow
    call PutCharAt
dfx:
    REST_AX_BX_CX_DX_SI
    ret
DrawField endp

;-------------------------------------------------------------------------------
; InputBox
; Purpose: edit one ASCIIZ line until Enter, Esc, Tab, Up, Down, or a click.
; Inputs:  DI = buffer, DL = col, DH = row, CL = max length, CH = 1 to mask
; Outputs: AL = ACT_ENTER / ACT_ESC / ACT_TAB / ACT_UP / ACT_DOWN / ACT_CLICK
;          fldChg = 1 if the text changed. Buffer stays ASCIIZ.
; Changes: AX, flags
;-------------------------------------------------------------------------------
InputBox proc
    SAVE_BX_CX_DX_SI_DI
    mov fPtr, di
    mov fCol, dl
    mov fRow, dh
    mov fMax, cl
    mov fMask, ch
    mov fldChg, 0
    mov fNoCur, 0
    mov si, di
    call StrLen
    mov bl, fMax
    xor bh, bh
    cmp ax, bx
    jbe ib_len
    mov ax, bx
    push di
    add di, ax
    mov byte ptr [di], 0
    pop di
ib_len:
    mov fldLen, al
    mov fldPos, al
    call HideMouse
    call DrawField
    call ShowMouse
ib_l:
    call WaitEvent
    cmp ax, EV_CLICK
    jne ib_key
    mov retAL, ACT_CLICK
    jmp ib_go
ib_key:
    mov ax, bx
    cmp al, KEY_ENTER
    jne ib_k1
    mov retAL, ACT_ENTER
    jmp ib_go
ib_k1:
    cmp al, KEY_ESC
    jne ib_k2
    mov retAL, ACT_ESC
    jmp ib_go
ib_k2:
    cmp al, KEY_TAB
    jne ib_k3
    mov retAL, ACT_TAB
    jmp ib_go
ib_k3:
    cmp ah, SCAN_STAB
    jne ib_k4
    mov retAL, ACT_UP
    jmp ib_go
ib_k4:
    cmp ah, SCAN_UP
    jne ib_k5
    mov retAL, ACT_UP
    jmp ib_go
ib_k5:
    cmp ah, SCAN_DN
    jne ib_k6
    mov retAL, ACT_DOWN
    jmp ib_go
ib_k6:
    cmp al, KEY_BS
    je ib_bs
    cmp al, 7Fh
    je ib_bs
    cmp ah, SCAN_LT
    jne ib_k7
    jmp ib_left
ib_k7:
    cmp ah, SCAN_RT
    jne ib_k8
    jmp ib_right
ib_k8:
    cmp ah, SCAN_DEL
    jne ib_k9
    jmp ib_del
ib_k9:
    cmp al, 32
    FAR_IF_B ib_l
    cmp al, 126
    FAR_IF_A ib_l
    jmp ib_ins
ib_bs:
    cmp fldPos, 0
    FAR_IF_E ib_l
    dec fldPos
    dec fldLen
    mov fldChg, 1
    mov bl, fldPos
    xor bh, bh
ib_bsl:
    mov si, fPtr
    add si, bx
    mov al, [si+1]
    mov [si], al
    or al, al
    FAR_IF_Z ib_paint
    inc bx
    jmp ib_bsl
ib_del:
    mov al, fldPos
    cmp al, fldLen
    FAR_IF_AE ib_l
    dec fldLen
    mov fldChg, 1
    mov bl, fldPos
    xor bh, bh
    jmp ib_bsl
ib_left:
    cmp fldPos, 0
    FAR_IF_E ib_l
    dec fldPos
    jmp ib_paint
ib_right:
    mov al, fldPos
    cmp al, fldLen
    FAR_IF_AE ib_l
    inc fldPos
    jmp ib_paint
ib_ins:
    mov bl, fldLen
    cmp bl, fMax
    FAR_IF_AE ib_l
    mov fldChg, 1
    mov bl, fldLen              ; index of the current null
    xor bh, bh
ib_sh:
    mov si, fPtr
    add si, bx
    mov ah, [si]
    mov [si+1], ah
    cmp bl, fldPos
    je ib_put
    dec bx
    jmp ib_sh
ib_put:
    mov si, fPtr
    add si, bx
    mov [si], al
    inc fldLen
    inc fldPos
ib_paint:
    call HideMouse
    call DrawField
    call ShowMouse
    jmp ib_l
ib_go:
    mov fNoCur, 1
    call HideMouse
    call DrawField
    call ShowMouse
    mov fNoCur, 0
    REST_BX_CX_DX_SI_DI
    mov al, retAL
    ret
InputBox endp

;===============================================================================
; DIALOGS
;===============================================================================

;-------------------------------------------------------------------------------
; FdPaint
; Purpose: redraw OK and Cancel to match fdFocus for the file and password dialogs.
; Inputs:  fdFocus
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
FdPaint proc
    SAVE_AX_CX_DX_SI
    call HideMouse
    mov dl, BTN_OX
    mov dh, BTN_RY
    mov cl, BTN_OW
    lea si, bOK
    mov al, 0
    cmp fdFocus, 2
    jne fp1
    mov al, 1
fp1:
    call DrawButton
    mov dl, BTN_CX
    mov dh, BTN_RY
    mov cl, BTN_CW
    lea si, bCan
    mov al, 0
    cmp fdFocus, 3
    jne fp2
    mov al, 1
fp2:
    call DrawButton
    call ShowMouse
    REST_AX_CX_DX_SI
    ret
FdPaint endp

;-------------------------------------------------------------------------------
; SetField
; Purpose: point the field editor at DI and draw it with no caret.
; Inputs:  DI = buffer, DL = column, DH = row, CL = max length, CH = mask
; Outputs: none
; Changes: flags. All registers are preserved.
;-------------------------------------------------------------------------------
SetField proc
    push ax
    push si
    mov fPtr, di
    mov fCol, dl
    mov fRow, dh
    mov fMax, cl
    mov fMask, ch
    mov fNoCur, 1
    mov si, di
    call StrLen
    mov fldLen, al
    mov fldPos, al
    call DrawField
    pop si
    pop ax
    ret
SetField endp

;-------------------------------------------------------------------------------
; DrawFDlg
; Purpose: draw the file-name dialog for fdMode (both / input only / output).
; Inputs:  fdMode, fdTitle, inName, outName
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawFDlg proc
    SAVE_AX_CX_DX_SI_DI
    mov dl, DG_C
    mov dh, DG_R
    mov cl, DG_W
    mov ch, DG_H
    mov al, 1
    mov si, fdTitle
    call DrawWindow
    cmp fdMode, FD_OUT
    FAR_IF_E dfo_only
    lea si, pInLab
    mov dl, FD_FX
    mov dh, FD_IR
    dec dh
    mov ah, COL_WIN
    call PrintAt
    lea di, inName
    mov dl, FD_FX
    mov dh, FD_IR
    mov cl, FLD_W
    mov ch, 0
    call SetField
    cmp fdMode, FD_IN
    jne dfo_both
    PRINT_AT pHintIn, FD_FX, 13, COL_WIN
    jmp dfo_btn
dfo_both:
    lea si, pOutLab
    mov dl, FD_FX
    mov dh, FD_OR
    dec dh
    mov ah, COL_WIN
    call PrintAt
    lea di, outName
    mov dl, FD_FX
    mov dh, FD_OR
    mov cl, FLD_W
    mov ch, 0
    call SetField
    jmp dfo_btn
dfo_only:
    PRINT_AT pInLab, FD_FX, 7, COL_WIN
    PRINT_AT inName, FD_FX, 8, COL_GOOD
    lea si, pOutLab
    mov dl, FD_FX
    mov dh, FD_OR
    dec dh
    mov ah, COL_WIN
    call PrintAt
    lea di, outName
    mov dl, FD_FX
    mov dh, FD_OR
    mov cl, FLD_W
    mov ch, 0
    call SetField
    PRINT_AT pHintOut, FD_FX, 13, COL_WIN
dfo_btn:
    REST_AX_CX_DX_SI_DI
    call FdPaint
    ret
DrawFDlg endp

;-------------------------------------------------------------------------------
; FdNext / FdPrev
; Purpose: move fdFocus through the controls that exist for this fdMode.
; Inputs:  fdMode, fdFocus
; Outputs: fdFocus
; Changes: flags
;-------------------------------------------------------------------------------
FdNext proc
    push ax
    mov al, fdFocus
    cmp fdMode, FD_BOTH
    jne fn_1
    inc al
    cmp al, 4
    jb fn_s
    xor al, al
    jmp fn_s
fn_1:
    cmp fdMode, FD_IN
    jne fn_2
    cmp al, 0
    jne fn_1a
    mov al, 2
    jmp fn_s
fn_1a:
    cmp al, 2
    jne fn_1b
    mov al, 3
    jmp fn_s
fn_1b:
    mov al, 0
    jmp fn_s
fn_2:
    cmp al, 1
    jne fn_2a
    mov al, 2
    jmp fn_s
fn_2a:
    cmp al, 2
    jne fn_2b
    mov al, 3
    jmp fn_s
fn_2b:
    mov al, 1
fn_s:
    mov fdFocus, al
    call FdPaint
    pop ax
    ret
FdNext endp

;-------------------------------------------------------------------------------
; FdPrev
; Purpose: move fdFocus backward through the controls this fdMode has.
; Inputs:  fdMode, fdFocus
; Outputs: fdFocus
; Changes: flags
;-------------------------------------------------------------------------------
FdPrev proc
    push ax
    mov al, fdFocus
    cmp fdMode, FD_BOTH
    jne fpv1
    cmp al, 0
    jne fpv1a
    mov al, 3
    jmp fpvs
fpv1a:
    dec al
    jmp fpvs
fpv1:
    cmp fdMode, FD_IN
    jne fpv2
    cmp al, 0
    jne fpv1b
    mov al, 3
    jmp fpvs
fpv1b:
    cmp al, 3
    jne fpv1c
    mov al, 2
    jmp fpvs
fpv1c:
    mov al, 0
    jmp fpvs
fpv2:
    cmp al, 1
    jne fpv2a
    mov al, 3
    jmp fpvs
fpv2a:
    cmp al, 2
    jne fpv2b
    mov al, 1
    jmp fpvs
fpv2b:
    mov al, 2
fpvs:
    mov fdFocus, al
    call FdPaint
    pop ax
    ret
FdPrev endp

;-------------------------------------------------------------------------------
; FdSuggest
; Purpose: fill outName from inName the first time the user leaves the input.
; Inputs:  curOp, fdMode, outTouch, inName
; Outputs: outName
; Changes: flags
;-------------------------------------------------------------------------------
FdSuggest proc
    push ax
    cmp fdMode, FD_BOTH
    jne fsg_x
    cmp outTouch, 1
    je fsg_x
    mov sgKind, 1
    cmp curOp, OP_ENC
    jne fsg_k
    mov sgKind, 2               ; encrypt-only suggests .ENC; both use .SZP
fsg_k:
    call Suggest
fsg_x:
    pop ax
    ret
FdSuggest endp

;-------------------------------------------------------------------------------
; FdTry
; Purpose: accept the dialog if the names are usable. Otherwise explain why.
; Inputs:  fdMode, inName, outName
; Outputs: dgRes = 1 on accept
; Changes: flags
;-------------------------------------------------------------------------------
FdTry proc
    SAVE_AX_SI_DI
    cmp fdMode, FD_OUT
    je ft_out
    cmp byte ptr inName, 0
    jne ft_inok
    lea si, mNoIn
    jmp ft_msg
ft_inok:
    cmp fdMode, FD_IN
    jne ft_out
    mov dgRes, 1
    jmp ft_x
ft_out:
    cmp byte ptr outName, 0
    jne ft_okn
    lea si, mNoOut
    jmp ft_msg
ft_okn:
    lea si, inName
    lea di, outName
    call StrEqI
    cmp al, 1
    jne ft_good
    lea si, mSame
    jmp ft_msg
ft_good:
    mov dgRes, 1
    jmp ft_x
ft_msg:
    mov al, MB_ERR
    call MessageBox
    call HideMouse
    call DrawFDlg
    call ShowMouse
ft_x:
    REST_AX_SI_DI
    ret
FdTry endp

;-------------------------------------------------------------------------------
; FdClick
; Purpose: apply one mouse click inside the file dialog.
; Inputs:  mouseCol, mouseRow, fdMode
; Outputs: dgRes = 2 cancel, dgRes = 3 means "try to accept"
; Changes: flags
;-------------------------------------------------------------------------------
FdClick proc
    SAVE_AX_CX_DX
    mov dl, BTN_CX
    mov dh, BTN_RY
    mov cl, BTN_CW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne fdc1
    mov dgRes, 2
    jmp fdc_x
fdc1:
    mov dl, BTN_OX
    mov dh, BTN_RY
    mov cl, BTN_OW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne fdc2
    mov dgRes, 3
    jmp fdc_x
fdc2:
    cmp fdMode, FD_OUT
    je fdc3
    mov dl, FD_FX
    mov dh, FD_IR
    mov cl, FLD_W
    mov ch, 1
    call HitBox
    cmp al, 1
    jne fdc3
    mov fdFocus, 0
    call FdPaint
    jmp fdc_x
fdc3:
    cmp fdMode, FD_IN
    je fdc_x
    mov dl, FD_FX
    mov dh, FD_OR
    mov cl, FLD_W
    mov ch, 1
    call HitBox
    cmp al, 1
    jne fdc_x
    call FdSuggest
    mov fdFocus, 1
    call FdPaint
fdc_x:
    REST_AX_CX_DX
    ret
FdClick endp

;-------------------------------------------------------------------------------
; FileDlg
; Purpose: ask for the input name, the output name, or both.
; Inputs:  fdMode, fdTitle. Mode FD_OUT keeps the names already stored.
; Outputs: CF = 0 and names filled on accept. CF = 1 and ERR_CANCEL on cancel.
; Changes: AX, flags
;-------------------------------------------------------------------------------
FileDlg proc
    SAVE_BX_CX_DX_SI_DI
    mov dgRes, 0
    cmp fdMode, FD_OUT
    je fl_m2
    lea di, inName
    mov cx, NAME_LEN
    call ClrBuf
    cmp fdMode, FD_IN
    je fl_m1
    lea di, outName
    mov cx, NAME_LEN
    call ClrBuf
    mov outTouch, 0
    mov fdFocus, 0
    jmp fl_go
fl_m1:
    mov fdFocus, 0
    jmp fl_go
fl_m2:
    mov fdFocus, 1
fl_go:
    call HideMouse
    call DrawFDlg
    call ShowMouse
fl_lp:
    cmp dgRes, 3
    jne fl_c2
    mov dgRes, 0
    jmp fl_acc
fl_c2:
    cmp dgRes, 0
    FAR_IF_NE fl_dn
    mov al, fdFocus
    cmp al, 0
    jne fl_f1
    cmp fdMode, FD_OUT
    je fl_btn
    jmp fl_edin
fl_f1:
    cmp al, 1
    jne fl_btn
    cmp fdMode, FD_IN
    je fl_btn
    jmp fl_edout
fl_btn:
    call WaitEvent
    cmp ax, EV_CLICK
    jne fl_bk
    call FdClick
    jmp fl_lp
fl_bk:
    mov ax, bx
    cmp al, KEY_ESC
    jne fl_b1
    jmp fl_can
fl_b1:
    cmp al, KEY_ENTER
    jne fl_b2
    cmp fdFocus, 3
    FAR_IF_E fl_can
    jmp fl_acc
fl_b2:
    cmp al, KEY_TAB
    je fl_bn
    cmp ah, SCAN_DN
    je fl_bn
    cmp ah, SCAN_RT
    jne fl_b3
fl_bn:
    call FdNext
    jmp fl_lp
fl_b3:
    cmp ah, SCAN_STAB
    je fl_bp
    cmp ah, SCAN_UP
    je fl_bp
    cmp ah, SCAN_LT
    FAR_IF_NE fl_lp
fl_bp:
    call FdPrev
    jmp fl_lp
fl_edin:
    lea di, inName
    mov dl, FD_FX
    mov dh, FD_IR
    mov cl, FLD_W
    mov ch, 0
    call InputBox
    cmp al, ACT_ESC
    jne fe1
    jmp fl_can
fe1:
    cmp al, ACT_CLICK
    jne fe2
    call FdClick
    jmp fl_lp
fe2:
    cmp al, ACT_ENTER
    jne fe3
    cmp fdMode, FD_IN
    jne fe2b
    jmp fl_acc
fe2b:
    call FdSuggest
    mov fdFocus, 1
    call FdPaint
    jmp fl_lp
fe3:
    cmp al, ACT_UP
    jne fe4
    call FdPrev
    jmp fl_lp
fe4:
    call FdSuggest
    call FdNext
    jmp fl_lp
fl_edout:
    lea di, outName
    mov dl, FD_FX
    mov dh, FD_OR
    mov cl, FLD_W
    mov ch, 0
    call InputBox
    cmp fldChg, 0
    je fo0
    mov outTouch, 1
fo0:
    cmp al, ACT_ESC
    jne fo1
    jmp fl_can
fo1:
    cmp al, ACT_CLICK
    jne fo2
    call FdClick
    jmp fl_lp
fo2:
    cmp al, ACT_ENTER
    jne fo3
    jmp fl_acc
fo3:
    cmp al, ACT_UP
    jne fo4
    call FdPrev
    jmp fl_lp
fo4:
    call FdNext
    jmp fl_lp
fl_acc:
    call FdTry
    jmp fl_lp
fl_can:
    mov dgRes, 2
    jmp fl_lp
fl_dn:
    REST_BX_CX_DX_SI_DI
    cmp dgRes, 1
    jne fl_cf
    clc
    ret
fl_cf:
    mov errCode, ERR_CANCEL
    stc
    ret
FileDlg endp


;-------------------------------------------------------------------------------
; DrawPDlg
; Purpose: draw the password dialog. pwdMode = 1 also asks for a confirmation.
; Inputs:  pwdMode, password, pwd2
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawPDlg proc
    SAVE_AX_CX_DX_SI_DI
    mov dl, DG_C
    mov dh, DG_R
    mov cl, DG_W
    mov ch, DG_H
    mov al, 1
    lea si, tPwd
    call DrawWindow
    lea si, pPwLab
    mov dl, PW_FX
    mov dh, PW_R1
    dec dh
    mov ah, COL_WIN
    call PrintAt
    lea di, password
    mov dl, PW_FX
    mov dh, PW_R1
    mov cl, PWD_MAX
    mov ch, 1
    call SetField
    cmp pwdMode, 1
    jne dp_btn
    lea si, pPw2Lab
    mov dl, PW_FX
    mov dh, PW_R2
    dec dh
    mov ah, COL_WIN
    call PrintAt
    lea di, pwd2
    mov dl, PW_FX
    mov dh, PW_R2
    mov cl, PWD_MAX
    mov ch, 1
    call SetField
dp_btn:
    REST_AX_CX_DX_SI_DI
    call FdPaint
    ret
DrawPDlg endp

;-------------------------------------------------------------------------------
; PwNext / PwPrev
; Purpose: cycle password-dialog focus. Focus 1 exists only in confirm mode.
; Inputs:  pwdMode, fdFocus
; Outputs: fdFocus
; Changes: flags
;-------------------------------------------------------------------------------
PwNext proc
    push ax
    mov al, fdFocus
    cmp pwdMode, 1
    jne pn_s
    inc al
    cmp al, 4
    jb pn_set
    xor al, al
    jmp pn_set
pn_s:
    cmp al, 0
    jne pn_a
    mov al, 2
    jmp pn_set
pn_a:
    cmp al, 2
    jne pn_b
    mov al, 3
    jmp pn_set
pn_b:
    mov al, 0
pn_set:
    mov fdFocus, al
    call FdPaint
    pop ax
    ret
PwNext endp

;-------------------------------------------------------------------------------
; PwPrev
; Purpose: move password-dialog focus backward. Focus 1 exists only in confirm mode.
; Inputs:  pwdMode, fdFocus
; Outputs: fdFocus
; Changes: flags
;-------------------------------------------------------------------------------
PwPrev proc
    push ax
    mov al, fdFocus
    cmp pwdMode, 1
    jne pv_s
    cmp al, 0
    jne pv_d
    mov al, 3
    jmp pv_set
pv_d:
    dec al
    jmp pv_set
pv_s:
    cmp al, 0
    jne pv_a
    mov al, 3
    jmp pv_set
pv_a:
    cmp al, 2
    jne pv_b
    mov al, 0
    jmp pv_set
pv_b:
    mov al, 2
pv_set:
    mov fdFocus, al
    call FdPaint
    pop ax
    ret
PwPrev endp

;-------------------------------------------------------------------------------
; PwTry
; Purpose: accept a non-empty password. In confirm mode the two copies must match.
; Inputs:  pwdMode, password, pwd2
; Outputs: dgRes = 1 and pwdLen set on success
; Changes: flags
;-------------------------------------------------------------------------------
PwTry proc
    SAVE_AX_SI_DI
    lea si, password
    call StrLen
    cmp ax, 0
    jne pyt1
    lea si, mShort
    jmp pyt_m
pyt1:
    cmp ax, PWD_MAX
    jbe pyt2
    lea si, mShort
    jmp pyt_m
pyt2:
    mov pwdLen, al
    cmp pwdMode, 1
    jne pyt_ok
    lea si, password
    lea di, pwd2
    call StrEq
    cmp al, 1
    je pyt_ok
    lea di, pwd2
    mov cx, 16
    call ClrBuf
    mov fdFocus, 1
    lea si, mMis
    jmp pyt_m
pyt_ok:
    mov dgRes, 1
    jmp pyt_x
pyt_m:
    mov al, MB_ERR
    call MessageBox
    call HideMouse
    call DrawPDlg
    call ShowMouse
pyt_x:
    REST_AX_SI_DI
    ret
PwTry endp

;-------------------------------------------------------------------------------
; PwClick
; Purpose: mouse click inside the password dialog.
; Inputs:  mouse position, pwdMode
; Outputs: dgRes = 2 cancel, 3 accept-attempt, or focus changed
; Changes: flags
;-------------------------------------------------------------------------------
PwClick proc
    SAVE_AX_CX_DX
    mov dl, BTN_CX
    mov dh, BTN_RY
    mov cl, BTN_CW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne pc1
    mov dgRes, 2
    jmp pc_x
pc1:
    mov dl, BTN_OX
    mov dh, BTN_RY
    mov cl, BTN_OW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne pc2
    mov dgRes, 3
    jmp pc_x
pc2:
    mov dl, PW_FX
    mov dh, PW_R1
    mov cl, PWD_MAX
    mov ch, 1
    call HitBox
    cmp al, 1
    jne pc3
    mov fdFocus, 0
    call FdPaint
    jmp pc_x
pc3:
    cmp pwdMode, 1
    jne pc_x
    mov dl, PW_FX
    mov dh, PW_R2
    mov cl, PWD_MAX
    mov ch, 1
    call HitBox
    cmp al, 1
    jne pc_x
    mov fdFocus, 1
    call FdPaint
pc_x:
    REST_AX_CX_DX
    ret
PwClick endp

;-------------------------------------------------------------------------------
; PwdDlg
; Purpose: ask for a password. pwdMode = 1 asks twice and compares.
; Inputs:  pwdMode
; Outputs: CF = 0 and password/pwdLen set. CF = 1 if the user cancels.
; Changes: AX, flags
;-------------------------------------------------------------------------------
PwdDlg proc
    SAVE_BX_CX_DX_SI_DI
    mov dgRes, 0
    mov fdFocus, 0
    lea di, password
    mov cx, 16
    call ClrBuf
    lea di, pwd2
    mov cx, 16
    call ClrBuf
    mov pwdLen, 0
    call HideMouse
    call DrawPDlg
    call ShowMouse
pw_lp:
    cmp dgRes, 3
    jne pw_c2
    mov dgRes, 0
    call PwTry
    jmp pw_lp
pw_c2:
    cmp dgRes, 0
    FAR_IF_NE pw_dn
    mov al, fdFocus
    cmp al, 0
    jne pw_f1
    jmp pw_e1
pw_f1:
    cmp al, 1
    jne pw_btn
    cmp pwdMode, 1
    jne pw_btn
    jmp pw_e2
pw_btn:
    call WaitEvent
    cmp ax, EV_CLICK
    jne pw_bk
    call PwClick
    jmp pw_lp
pw_bk:
    mov ax, bx
    cmp al, KEY_ESC
    jne pw_b1
    jmp pw_can
pw_b1:
    cmp al, KEY_ENTER
    jne pw_b2
    cmp fdFocus, 3
    FAR_IF_E pw_can
    call PwTry
    jmp pw_lp
pw_b2:
    cmp al, KEY_TAB
    je pw_bn
    cmp ah, SCAN_DN
    je pw_bn
    cmp ah, SCAN_RT
    jne pw_b3
pw_bn:
    call PwNext
    jmp pw_lp
pw_b3:
    cmp ah, SCAN_STAB
    je pw_bp
    cmp ah, SCAN_UP
    je pw_bp
    cmp ah, SCAN_LT
    FAR_IF_NE pw_lp
pw_bp:
    call PwPrev
    jmp pw_lp
pw_e1:
    lea di, password
    mov dl, PW_FX
    mov dh, PW_R1
    mov cl, PWD_MAX
    mov ch, 1
    call InputBox
    cmp al, ACT_ESC
    jne pe1
    jmp pw_can
pe1:
    cmp al, ACT_CLICK
    jne pe2
    call PwClick
    jmp pw_lp
pe2:
    cmp al, ACT_ENTER
    jne pe3
    cmp pwdMode, 1
    jne pe_try
    mov fdFocus, 1
    call FdPaint
    jmp pw_lp
pe_try:
    call PwTry
    jmp pw_lp
pe3:
    cmp al, ACT_UP
    jne pe4
    call PwPrev
    jmp pw_lp
pe4:
    call PwNext
    jmp pw_lp
pw_e2:
    lea di, pwd2
    mov dl, PW_FX
    mov dh, PW_R2
    mov cl, PWD_MAX
    mov ch, 1
    call InputBox
    cmp al, ACT_ESC
    jne pe5
    jmp pw_can
pe5:
    cmp al, ACT_CLICK
    jne pe6
    call PwClick
    jmp pw_lp
pe6:
    cmp al, ACT_ENTER
    jne pe7
    call PwTry
    jmp pw_lp
pe7:
    cmp al, ACT_UP
    jne pe8
    call PwPrev
    jmp pw_lp
pe8:
    call PwNext
    jmp pw_lp
pw_can:
    mov dgRes, 2
    jmp pw_lp
pw_dn:
    REST_BX_CX_DX_SI_DI
    cmp dgRes, 1
    jne pw_cf
    clc
    ret
pw_cf:
    mov errCode, ERR_CANCEL
    stc
    ret
PwdDlg endp

;-------------------------------------------------------------------------------
; MessageBox
; Purpose: modal info, error, or yes/no box.
; Inputs:  AL = MB_INFO, MB_ERR or MB_ASK. SI = ASCIIZ message.
; Outputs: AL = 1 for OK/Yes, AL = 0 for No/Esc (Esc dismisses an info box as OK)
; Changes: AX, flags
;-------------------------------------------------------------------------------
MessageBox proc
    SAVE_BX_CX_DX_SI_DI
    mov mbType, al
    mov mbPtr, si
    mov mbFocus, 0
    mov mbRes, 0
    call HideMouse
    call DrawMBox
    call ShowMouse
mb_l:
    call WaitEvent
    cmp ax, EV_CLICK
    jne mb_k
    call MbClick
    cmp mbRes, 0
    je mb_l
    jmp mb_dn
mb_k:
    mov ax, bx
    cmp al, KEY_ESC
    jne mb_k1
    mov retAL, 0
    cmp mbType, MB_ASK
    FAR_IF_E mb_dn
    mov retAL, 1
    jmp mb_dn
mb_k1:
    cmp al, KEY_ENTER
    jne mb_k2
    mov retAL, 1
    cmp mbType, MB_ASK
    jne mb_dn
    cmp mbFocus, 0
    je mb_dn
    mov retAL, 0
    jmp mb_dn
mb_k2:
    cmp mbType, MB_ASK
    jne mb_l
    cmp al, 'Y'
    je mb_yes
    cmp al, 'y'
    je mb_yes
    cmp al, 'N'
    je mb_no
    cmp al, 'n'
    jne mb_k3
mb_no:
    mov retAL, 0
    jmp mb_dn
mb_yes:
    mov retAL, 1
    jmp mb_dn
mb_k3:
    cmp al, KEY_TAB
    je mb_sw
    cmp ah, SCAN_LT
    je mb_sw
    cmp ah, SCAN_RT
    je mb_sw
    cmp ah, SCAN_STAB
    FAR_IF_NE mb_l
mb_sw:
    xor mbFocus, 1
    call HideMouse
    call DrawMBBtns
    call ShowMouse
    jmp mb_l
mb_dn:
    REST_BX_CX_DX_SI_DI
    mov al, retAL
    ret
MessageBox endp

;-------------------------------------------------------------------------------
; DrawMBox
; Purpose: draw the message-box frame, its text, and its buttons.
; Inputs:  mbType, mbPtr
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawMBox proc
    SAVE_AX_CX_DX_SI
    mov dl, DG_C
    mov dh, DG_R
    mov cl, DG_W
    mov ch, DG_H
    mov al, 1
    lea si, tInfo
    cmp mbType, MB_ERR
    jne dm1
    lea si, tError
    jmp dm2
dm1:
    cmp mbType, MB_ASK
    jne dm2
    lea si, tAsk
dm2:
    call DrawWindow
    cmp mbType, MB_ERR
    jne dm3
    mov dl, DG_C
    inc dl
    mov dh, DG_R
    inc dh
    mov cl, DG_W
    sub cl, 2
    mov ch, 1
    mov al, ' '
    mov ah, COL_ERRT
    call FillRect
    lea si, tError
    mov dl, DG_C
    inc dl
    mov dh, DG_R
    inc dh
    mov cl, DG_W
    sub cl, 2
    mov ah, COL_ERRT
    call CenterTxt
dm3:
    mov si, mbPtr
    mov dl, MB_TX
    mov dh, MB_TY
    mov ah, COL_WIN
    cmp mbType, MB_ERR
    jne dm4
    mov ah, COL_ERR
dm4:
    mov cl, MB_TW
    call PrintLim
    call DrawMBBtns
    REST_AX_CX_DX_SI
    ret
DrawMBox endp

;-------------------------------------------------------------------------------
; DrawMBBtns
; Purpose: draw the message-box buttons: OK, or Yes and No.
; Inputs:  mbType, mbFocus
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DrawMBBtns proc
    SAVE_AX_CX_DX_SI
    cmp mbType, MB_ASK
    je dmb_ask
    mov dl, MB_OKC
    mov dh, BTN_RY
    mov cl, MB_OKW
    lea si, bOK
    mov al, 1
    call DrawButton
    jmp dmb_x
dmb_ask:
    mov dl, BTN_OX
    mov dh, BTN_RY
    mov cl, BTN_OW
    lea si, bYes
    mov al, 0
    cmp mbFocus, 0
    jne dmb1
    mov al, 1
dmb1:
    call DrawButton
    mov dl, BTN_CX
    mov dh, BTN_RY
    mov cl, BTN_CW
    lea si, bNo
    mov al, 0
    cmp mbFocus, 1
    jne dmb2
    mov al, 1
dmb2:
    call DrawButton
dmb_x:
    REST_AX_CX_DX_SI
    ret
DrawMBBtns endp

;-------------------------------------------------------------------------------
; MbClick
; Purpose: hit-test the message-box buttons and record which one was pressed.
; Inputs:  mbType, mouse position
; Outputs: mbRes = 1 and retAL set when a button was hit
; Changes: flags
;-------------------------------------------------------------------------------
MbClick proc
    SAVE_AX_CX_DX
    mov mbRes, 0
    cmp mbType, MB_ASK
    je mbc_ask
    mov dl, MB_OKC
    mov dh, BTN_RY
    mov cl, MB_OKW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne mbc_x
    mov retAL, 1
    mov mbRes, 1
    jmp mbc_x
mbc_ask:
    mov dl, BTN_OX
    mov dh, BTN_RY
    mov cl, BTN_OW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne mbc_n
    mov retAL, 1
    mov mbRes, 1
    jmp mbc_x
mbc_n:
    mov dl, BTN_CX
    mov dh, BTN_RY
    mov cl, BTN_CW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne mbc_x
    mov retAL, 0
    mov mbRes, 1
mbc_x:
    REST_AX_CX_DX
    ret
MbClick endp

;-------------------------------------------------------------------------------
; ProgressBar
; Purpose: redraw only the bar and the percent (0..100 in AX).
; Inputs:  AX = percent
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
ProgressBar proc
    SAVE_AX_BX_CX_DX
    cmp ax, 100
    jbe pb_c
    mov ax, 100
pb_c:
    mov pbPct, ax
    mov bx, BAR_W
    mul bx                      ; AX * BAR_W, result fits in 16 bits
    mov bx, 100
    xor dx, dx
    div bx
    mov pbFill, ax
    mov cl, 0
pb_l:
    cmp cl, BAR_W
    jae pb_n
    mov ch, 0
    cmp cx, pbFill
    jae pb_e
    mov al, BAR_ON
    mov ah, COL_BARF
    jmp pb_p
pb_e:
    mov al, BAR_OFF
    mov ah, COL_BARE
pb_p:
    mov dl, BAR_C
    add dl, cl
    mov dh, BAR_R
    call PutCharAt
    inc cl
    jmp pb_l
pb_n:
    mov ax, pbPct
    mov bx, 100
    xor dx, dx
    div bx                      ; AL = hundreds, DX = remainder
    add al, '0'
    mov pbD1, al
    mov ax, dx
    mov bl, 10
    div bl                      ; AL = tens, AH = ones. AX was <= 99.
    add al, '0'
    mov pbD2, al
    mov al, ah
    add al, '0'
    mov pbD3, al
    cmp pbD1, '0'
    jne pb_t
    mov pbD1, ' '
    cmp pbD2, '0'
    jne pb_t
    mov pbD2, ' '
pb_t:
    mov dl, PCT_C
    mov dh, PCT_R
    mov al, pbD1
    mov ah, COL_WIN
    call PutCharAt
    inc dl
    mov al, pbD2
    call PutCharAt
    inc dl
    mov al, pbD3
    call PutCharAt
    inc dl
    mov al, '%'
    call PutCharAt
    REST_AX_BX_CX_DX
    ret
ProgressBar endp

;-------------------------------------------------------------------------------
; ProgOpen / UpdProg
; Purpose: show the working dialog, then refresh the bar after every block.
; Inputs:  actPtr, procLo/Hi, fileLo/Hi
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
ProgOpen proc
    SAVE_AX_CX_DX_SI
    call HideMouse
    lea ax, mWork
    mov stTxt, ax
    call DrawStatus
    mov dl, DG_C
    mov dh, DG_R
    mov cl, DG_W
    mov ch, DG_H
    mov al, 1
    lea si, tWork
    call DrawWindow
    mov si, actPtr
    mov dl, PG_TX
    mov dh, PG_R1
    mov ah, COL_GOOD
    call PrintAt
    PRINT_AT mWait, PG_TX, PG_R2, COL_WIN
    mov dl, BAR_C
    dec dl
    mov dh, BAR_R
    mov al, '['
    mov ah, COL_WIN
    call PutCharAt
    mov dl, BAR_C
    mov al, BAR_W
    add dl, al
    mov al, ']'
    mov ah, COL_WIN
    call PutCharAt
    mov ax, 0
    call ProgressBar
    call ShowMouse
    REST_AX_CX_DX_SI
    ret
ProgOpen endp

;-------------------------------------------------------------------------------
; UpdProg
; Purpose: recompute the percent and redraw the progress bar.
; Inputs:  procLo/Hi, fileLo/Hi
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
UpdProg proc
    SAVE_AX_BX_CX_DX
    mov ax, fileLo
    or ax, fileHi
    jnz up_h
    mov ax, 100
    jmp up_d
up_h:
    mov ax, procLo
    mov dx, procHi
    mov bx, fileLo
    mov cx, fileHi
    call Percent
    cmp ax, 100
    jbe up_d
    mov ax, 100
up_d:
    call HideMouse
    call ProgressBar
    call ShowMouse
    REST_AX_BX_CX_DX
    ret
UpdProg endp

;-------------------------------------------------------------------------------
; BuildRes / ResultDlg
; Purpose: show original size, output size, percent and what was done.
; Inputs:  orig*, out*, actPtr, errCode, doEncode, ln buffers
; Outputs: none. Waits until the user accepts.
; Changes: flags
;-------------------------------------------------------------------------------
BuildRes proc
    SAVE_AX_BX_CX_DX_SI_DI
    lea di, ln1
    mov byte ptr [di], 0
    lea si, pStat
    call AppStr
    lea si, mSucc
    cmp errCode, 0
    je br_s
    lea si, mFail
br_s:
    call AppStr
    lea di, ln2
    mov byte ptr [di], 0
    lea si, pAct
    call AppStr
    mov si, actPtr
    call AppStr
    mov ax, origLo
    mov dx, origHi
    call FmtU32
    lea di, ln3
    mov byte ptr [di], 0
    lea si, pOrig
    call AppStr
    lea si, numTxt
    call AppStr
    mov ax, outLo
    mov dx, outHi
    call FmtU32
    lea di, ln4
    mov byte ptr [di], 0
    lea si, pOutSz
    call AppStr
    lea si, numTxt
    call AppStr
    lea di, ln5
    mov byte ptr [di], 0
    mov ax, origLo
    or ax, origHi
    jnz br_p
    lea si, mNA
    call AppStr
    jmp br_w
br_p:
    mov ax, outLo
    mov dx, outHi
    mov bx, origLo
    mov cx, origHi
    call Cmp32
    ja br_g
    jb br_sm
    mov cmpRes, 0
    jmp br_wrd
br_g:
    mov cmpRes, 1
    jmp br_wrd
br_sm:
    mov cmpRes, 2
br_wrd:
    lea si, pSaved
    cmp cmpRes, 1
    jne br_ap
    lea si, pGrew
br_ap:
    call AppStr
    cmp cmpRes, 1
    jne br_d2
    mov ax, outLo
    mov dx, outHi
    sub ax, origLo
    sbb dx, origHi
    jmp br_pc
br_d2:
    cmp cmpRes, 2
    jne br_d0
    mov ax, origLo
    mov dx, origHi
    sub ax, outLo
    sbb dx, outHi
    jmp br_pc
br_d0:
    xor ax, ax
    xor dx, dx
br_pc:
    mov bx, origLo
    mov cx, origHi
    call Percent
    cmp ax, 999
    jbe br_cap
    mov ax, 999
br_cap:
    xor dx, dx
    call FmtU32
    lea si, numTxt
    call AppStr
    lea si, pPct
    call AppStr
br_w:
    lea di, ln6
    mov byte ptr [di], 0
    cmp errCode, ERR_DMG
    jne br_w2
    lea si, mDmg
    call AppStr
    jmp br_dn
br_w2:
    cmp doEncode, 1
    jne br_dn
    mov ax, outLo
    mov dx, outHi
    mov bx, origLo
    mov cx, origHi
    call Cmp32
    jbe br_dn
    lea si, mWarn
    call AppStr
br_dn:
    REST_AX_BX_CX_DX_SI_DI
    ret
BuildRes endp

;-------------------------------------------------------------------------------
; ResultDlg
; Purpose: draw the result window and wait for OK, Enter, or Esc.
; Inputs:  lines from BuildRes, errCode
; Outputs: none. Returns when the user accepts.
; Changes: flags
;-------------------------------------------------------------------------------
ResultDlg proc
    SAVE_AX_CX_DX_SI
    call BuildRes
    call HideMouse
    mov dl, DG_C
    mov dh, DG_R
    mov cl, DG_W
    mov ch, DG_H
    mov al, 1
    lea si, tResult
    call DrawWindow
    lea si, ln1
    mov dl, RS_TX
    mov dh, RS_R1
    mov ah, COL_GOOD
    cmp errCode, 0
    je rd1
    mov ah, COL_ERR
rd1:
    call PrintAt
    PRINT_AT ln2, RS_TX, RS_R2, COL_WIN
    lea si, ln3
    mov dh, RS_R3
    call PrintAt
    lea si, ln4
    mov dh, RS_R4
    call PrintAt
    lea si, ln5
    mov dh, RS_R5
    call PrintAt
    lea si, ln6
    mov dh, RS_R6
    mov ah, COL_WARN
    cmp errCode, ERR_DMG
    jne rd2
    mov ah, COL_ERR
rd2:
    call PrintAt
    mov dl, MB_OKC
    mov dh, BTN_RY
    mov cl, MB_OKW
    lea si, bOK
    mov al, 1
    call DrawButton
    call ShowMouse
rd_w:
    call WaitEvent
    cmp ax, EV_CLICK
    jne rd_k
    mov dl, MB_OKC
    mov dh, BTN_RY
    mov cl, MB_OKW
    mov ch, 1
    call HitBox
    cmp al, 1
    jne rd_w
    jmp rsd_x
rd_k:
    cmp bl, KEY_ENTER
    je rsd_x
    cmp bl, KEY_ESC
    jne rd_w
rsd_x:
    REST_AX_CX_DX_SI
    ret
ResultDlg endp

;===============================================================================
; STRINGS AND NUMBERS
;===============================================================================

;-------------------------------------------------------------------------------
; StrLen
; Purpose: length of an ASCIIZ string, not counting the zero.
; Inputs:  SI = string
; Outputs: AX = length
; Changes: AX, flags
;-------------------------------------------------------------------------------
StrLen proc
    push si
    xor ax, ax
sl_l:
    cmp byte ptr [si], 0
    je sl_x
    inc si
    inc ax
    jmp sl_l
sl_x:
    pop si
    ret
StrLen endp

;-------------------------------------------------------------------------------
; StrEqI
; Purpose: case-insensitive ASCIIZ compare.
; Inputs:  SI and DI = strings
; Outputs: AL = 1 if equal, else 0
; Changes: AX, flags
;-------------------------------------------------------------------------------
StrEqI proc
    SAVE_BX_SI_DI
    mov bl, 1
se_l:
    mov al, [si]
    mov ah, [di]
    cmp al, 'a'
    jb se_u1
    cmp al, 'z'
    ja se_u1
    sub al, 32
se_u1:
    cmp ah, 'a'
    jb se_u2
    cmp ah, 'z'
    ja se_u2
    sub ah, 32
se_u2:
    cmp al, ah
    je se_c
    mov bl, 0
    jmp se_d
se_c:
    or al, al
    jz se_d
    inc si
    inc di
    jmp se_l
se_d:
    mov retAL, bl
    REST_BX_SI_DI
    mov al, retAL
    ret
StrEqI endp

;-------------------------------------------------------------------------------
; StrEq
; Purpose: exact ASCIIZ compare.
; Inputs:  SI and DI = strings
; Outputs: AL = 1 if equal, else 0
; Changes: AX, flags
;-------------------------------------------------------------------------------
StrEq proc
    SAVE_BX_SI_DI
    mov bl, 1
sq_l:
    mov al, [si]
    mov ah, [di]
    cmp al, ah
    je sq_c
    mov bl, 0
    jmp sq_d
sq_c:
    or al, al
    jz sq_d
    inc si
    inc di
    jmp sq_l
sq_d:
    mov retAL, bl
    REST_BX_SI_DI
    mov al, retAL
    ret
StrEq endp

;-------------------------------------------------------------------------------
; ClrBuf
; Purpose: zero CX bytes at DI.
; Inputs:  DI, CX
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
ClrBuf proc
    push ax
    push cx
    push di
    jcxz cz_x
    xor al, al
cz_l:
    mov [di], al
    inc di
    loop cz_l
cz_x:
    pop di
    pop cx
    pop ax
    ret
ClrBuf endp

;-------------------------------------------------------------------------------
; AppStr
; Purpose: append ASCIIZ SI onto the ASCIIZ string at DI.
; Inputs:  SI source, DI current end (the existing null, or the start)
; Outputs: DI points at the new null. Caller must keep the line buffer large.
; Changes: DI, flags
;-------------------------------------------------------------------------------
AppStr proc
    push ax
    push si
as_l:
    mov al, [si]
    or al, al
    jz as_z
    mov [di], al
    inc si
    inc di
    jmp as_l
as_z:
    mov byte ptr [di], 0
    pop si
    pop ax
    ret
AppStr endp

;-------------------------------------------------------------------------------
; AppCh
; Purpose: append AL to outName if there is still room (62 chars + null).
; Inputs:  AL = character, outLen, outName
; Outputs: outLen, outName
; Changes: flags
;-------------------------------------------------------------------------------
AppCh proc
    push ax
    push di
    cmp outLen, 62
    jae ac_x
    lea di, outName
    add di, outLen
    mov [di], al
    inc outLen
    mov byte ptr [di+1], 0
ac_x:
    pop di
    pop ax
    ret
AppCh endp

;-------------------------------------------------------------------------------
; FmtU32
; Purpose: turn the unsigned 32-bit value DX:AX into ASCIIZ at numTxt.
; Inputs:  DX = high word, AX = low word
; Outputs: numTxt
; Changes: flags
; The divide is split so the quotient always fits in 16 bits:
;   high/10, then (remainder:low)/10. The second dividend is at most 655359.
;-------------------------------------------------------------------------------
FmtU32 proc
    SAVE_AX_BX_CX_DX_SI_DI
    lea di, numTxt
    xor cx, cx
    mov bx, 10
fu_l:
    push ax
    mov ax, dx
    xor dx, dx
    div bx
    mov si, ax                  ; new high word
    pop ax
    div bx                      ; DX:AX / 10, AX = new low, DX = digit
    push dx
    mov dx, si
    inc cx
    push bx
    mov bx, ax
    or bx, dx
    pop bx
    jnz fu_l
fu_w:
    pop ax
    add al, '0'
    mov [di], al
    inc di
    loop fu_w
    mov byte ptr [di], 0
    REST_AX_BX_CX_DX_SI_DI
    ret
FmtU32 endp

;-------------------------------------------------------------------------------
; Cmp32
; Purpose: unsigned compare of DX:AX with CX:BX (high:low).
; Inputs:  DX:AX = A, CX:BX = B
; Outputs: flags as if CMP A, B had been done (JA / JB / JE)
; Changes: flags. Call and use the flags immediately.
;-------------------------------------------------------------------------------
Cmp32 proc
    cmp dx, cx
    jne cm_d
    cmp ax, bx
cm_d:
    ret
Cmp32 endp

;-------------------------------------------------------------------------------
; Percent
; Purpose: 100 * (DX:AX) / (CX:BX), scaled down so the multiply fits in 16 bits.
; Inputs:  DX:AX = numerator, CX:BX = denominator
; Outputs: AX = 0..999, or 100 if the denominator scales away while the
;          numerator does not (the real ratio is larger than the cap).
;          AX = 0FFFFh if the denominator is zero.
; Changes: AX, flags
;-------------------------------------------------------------------------------
Percent proc
    push bx
    push cx
    push dx
    push si
    mov pNumLo, ax
    mov pNumHi, dx
    mov pDenLo, bx
    mov pDenHi, cx
    mov ax, pDenLo
    or ax, pDenHi
    jnz pc_sc
    mov ax, 0FFFFh
    jmp pc_r
pc_sc:
    mov ax, pNumHi
    or ax, pDenHi
    jnz pc_sh
    mov ax, pNumLo
    cmp ax, 655
    ja pc_sh
    mov ax, pDenLo
    cmp ax, 655
    ja pc_sh
    jmp pc_div
pc_sh:
    shr pNumHi, 1
    rcr pNumLo, 1
    shr pDenHi, 1
    rcr pDenLo, 1
    jmp pc_sc
pc_div:
    mov ax, pDenLo
    or ax, ax
    jnz pc_do
    mov ax, pNumLo
    or ax, pNumHi
    jnz pc_big
    xor ax, ax
    jmp pc_r
pc_big:
    mov ax, 100
    jmp pc_r
pc_do:
    mov ax, pNumLo
    mov bx, 100
    mul bx
    mov bx, pDenLo
    div bx
    cmp ax, 999
    jbe pc_r
    mov ax, 999
pc_r:
    pop si
    pop dx
    pop cx
    pop bx
    ret
Percent endp

;===============================================================================
; NAMES AND HEADER
;===============================================================================

;-------------------------------------------------------------------------------
; FindName
; Purpose: locate the filename portion of inName (after the last \ / or :).
; Inputs:  inName
; Outputs: namePtr = first character of the filename, nameEnd = the null
; Changes: flags
;-------------------------------------------------------------------------------
FindName proc
    push ax
    push si
    lea si, inName
    mov namePtr, si
fn_l:
    mov al, [si]
    or al, al
    jz fn_z
    cmp al, 5Ch                 ; backslash
    je fnm_s
    cmp al, '/'
    je fnm_s
    cmp al, ':'
    je fnm_s
    inc si
    jmp fn_l
fnm_s:
    inc si
    mov namePtr, si
    jmp fn_l
fn_z:
    mov nameEnd, si
    pop si
    pop ax
    ret
FindName endp

;-------------------------------------------------------------------------------
; FindDot
; Purpose: find the last dot in the filename and the end of the 8-char base.
; Inputs:  inName
; Outputs: dotF, dotP, baseE, namePtr, nameEnd
; Changes: flags
;-------------------------------------------------------------------------------
FindDot proc
    push ax
    push si
    call FindName
    mov si, namePtr
    mov dotF, 0
fdl:
    cmp si, nameEnd
    jae fde
    mov al, [si]
    cmp al, '.'
    jne fdn
    mov dotF, 1
    mov dotP, si
fdn:
    inc si
    jmp fdl
fde:
    mov ax, nameEnd
    cmp dotF, 1
    jne fds
    mov ax, dotP
fds:
    mov baseE, ax
    pop si
    pop ax
    ret
FindDot endp

;-------------------------------------------------------------------------------
; SaveExt
; Purpose: store the input file's extension in the header, space-padded to 3.
; Inputs:  inName
; Outputs: hdrBuf bytes 5..7
; Changes: flags
;-------------------------------------------------------------------------------
SaveExt proc
    push ax
    push bx
    push si
    push di
    call FindDot
    lea di, hdrBuf
    add di, 5
    mov byte ptr [di], ' '
    mov byte ptr [di+1], ' '
    mov byte ptr [di+2], ' '
    cmp dotF, 1
    jne sx_x
    mov si, dotP
    inc si
    mov bx, 0
sxl:
    cmp bx, 3
    jae sx_x
    mov al, [si]
    or al, al
    jz sx_x
    cmp al, ' '
    je sx_x
    mov [di+bx], al
    inc si
    inc bx
    jmp sxl
sx_x:
    pop di
    pop si
    pop bx
    pop ax
    ret
SaveExt endp

;-------------------------------------------------------------------------------
; PrepExt
; Purpose: turn the header extension into an ASCIIZ string for the suggestion.
; Inputs:  hdrBuf+5
; Outputs: extWrk. Blank becomes "OUT".
; Changes: flags
;-------------------------------------------------------------------------------
PrepExt proc
    push ax
    push cx
    push si
    push di
    lea si, hdrBuf
    add si, 5
    lea di, extWrk
    mov cx, 3
pel:
    cmp cx, 0
    je pez
    mov al, [si]
    cmp al, ' '
    je pez
    or al, al
    jz pez
    mov [di], al
    inc di
    inc si
    dec cx
    jmp pel
pez:
    mov byte ptr [di], 0
    cmp byte ptr extWrk, 0
    jne pex
    mov byte ptr extWrk, 'O'
    mov byte ptr extWrk+1, 'U'
    mov byte ptr extWrk+2, 'T'
    mov byte ptr extWrk+3, 0
pex:
    pop di
    pop si
    pop cx
    pop ax
    ret
PrepExt endp

;-------------------------------------------------------------------------------
; Suggest
; Purpose: build outName as path + up to 8-character base + '.' + extension.
;          sgKind 1 = SZP, 2 = ENC, 3 = extWrk. If that collides with the
;          input name, the last character is changed to '2'.
; Inputs:  inName, sgKind, extWrk
; Outputs: outName
; Changes: flags
;-------------------------------------------------------------------------------
Suggest proc
    push ax
    push bx
    push cx
    push si
    mov outLen, 0
    mov byte ptr outName, 0
    call FindDot
    lea si, inName
sg_p:
    cmp si, namePtr
    jae sg_b
    mov al, [si]
    call AppCh
    inc si
    jmp sg_p
sg_b:
    mov cx, 8
    mov si, namePtr
    mov baseN, 0
sg_bl:
    cmp cx, 0
    je sg_bd
    cmp si, baseE
    jae sg_bd
    mov al, [si]
    call AppCh
    inc si
    inc baseN
    dec cx
    jmp sg_bl
sg_bd:
    cmp baseN, 0
    jne sg_dot
    mov al, 'O'
    call AppCh
    mov al, 'U'
    call AppCh
    mov al, 'T'
    call AppCh
sg_dot:
    mov al, '.'
    call AppCh
    lea si, eSZP
    cmp sgKind, 2
    jne sg_k3
    lea si, eENC
    jmp sg_c
sg_k3:
    cmp sgKind, 3
    jne sg_c
    lea si, extWrk
sg_c:
    mov cx, 3
sg_cl:
    cmp cx, 0
    je sg_eq
    mov al, [si]
    or al, al
    jz sg_eq
    call AppCh
    inc si
    dec cx
    jmp sg_cl
sg_eq:
    lea si, inName
    lea di, outName
    call StrEqI
    cmp al, 1
    jne sg_x
    mov ax, outLen
    or ax, ax
    jz sg_x
    lea di, outName
    add di, ax
    dec di
    mov byte ptr [di], '2'
sg_x:
    pop si
    pop cx
    pop bx
    pop ax
    ret
Suggest endp

;-------------------------------------------------------------------------------
; BuildHdr
; Purpose: fill magic, flags, password hash and the original size.
;          Extension bytes are left as SaveExt stored them.
; Inputs:  doEncode, doEncOut, pwdHash, origLo/Hi, hdrBuf
; Outputs: hdrBuf
; Changes: flags
;-------------------------------------------------------------------------------
BuildHdr proc
    push ax
    push si
    lea si, hdrBuf
    mov byte ptr [si], MAGIC_S
    mov byte ptr [si+1], MAGIC_Z
    mov al, 0
    cmp doEncode, 1
    jne bh1
    or al, FLAG_RLE
bh1:
    cmp doEncOut, 1
    jne bh2
    or al, FLAG_ENC
bh2:
    mov [si+2], al
    xor ax, ax
    cmp doEncOut, 1
    jne bh3
    mov ax, pwdHash
bh3:
    mov [si+3], ax
    mov ax, origLo
    mov [si+8], ax
    mov ax, origHi
    mov [si+10], ax
    pop si
    pop ax
    ret
BuildHdr endp

;===============================================================================
; DOS FILE HELPERS
;===============================================================================

;-------------------------------------------------------------------------------
; SetDosErr
; Purpose: map a DOS error code in AX onto errCode.
; Inputs:  AX = DOS code
; Outputs: errCode
; Changes: flags
;-------------------------------------------------------------------------------
SetDosErr proc
    push ax
    cmp ax, 2
    jne sd1
    mov errCode, ERR_NOTFND
    jmp sdx
sd1:
    cmp ax, 3
    jne sd2
    mov errCode, ERR_PATH
    jmp sdx
sd2:
    cmp ax, 5
    jne sd3
    mov errCode, ERR_DENY
    jmp sdx
sd3:
    mov errCode, ERR_DOS
sdx:
    pop ax
    ret
SetDosErr endp

;-------------------------------------------------------------------------------
; ErrText
; Purpose: point SI at a message for the current errCode.
; Inputs:  errCode
; Outputs: SI
; Changes: SI, flags
;-------------------------------------------------------------------------------
ErrText proc
    mov al, errCode
    cmp al, ERR_CANCEL
    jne et0
    lea si, mEmpty
    ret
et0:
    cmp al, ERR_NOTFND
    jne et1
    lea si, mNotFnd
    ret
et1:
    cmp al, ERR_PATH
    jne et2
    lea si, mPath
    ret
et2:
    cmp al, ERR_DENY
    jne et3
    lea si, mDeny
    ret
et3:
    cmp al, ERR_NOCRT
    jne et4
    lea si, mNoCrt
    ret
et4:
    cmp al, ERR_SAME
    jne et5
    lea si, mSame
    ret
et5:
    cmp al, ERR_READ
    jne et6
    lea si, mRead
    ret
et6:
    cmp al, ERR_WRITE
    jne et7
    lea si, mDisk
    ret
et7:
    cmp al, ERR_MAGIC
    jne et8
    lea si, mMagic
    ret
et8:
    cmp al, ERR_SMALL
    jne et9
    lea si, mSmall
    ret
et9:
    cmp al, ERR_DMG
    jne et10
    lea si, mDmg
    ret
et10:
    lea si, mDos
    ret
ErrText endp

;-------------------------------------------------------------------------------
; OpenIn
; Purpose: open the input file read-only. The input is never written or deleted.
; Inputs:  inName
; Outputs: inHandle. CF = 1 on error.
; Changes: flags
;-------------------------------------------------------------------------------
OpenIn proc
    push ax
    push dx
    mov cfTmp, 1
    mov ah, 3Dh
    mov al, 0                   ; read only
    lea dx, inName
    int 21h
    jc oi_e
    mov inHandle, ax
    mov cfTmp, 0
    jmp oi_x
oi_e:
    call SetDosErr
oi_x:
    pop dx
    pop ax
    RET_CF
OpenIn endp

;-------------------------------------------------------------------------------
; CreateOut
; Purpose: create or truncate the output file.
; Inputs:  outName
; Outputs: outHandle, outMade = 1. CF = 1 on error.
; Changes: flags
;-------------------------------------------------------------------------------
CreateOut proc
    SAVE_AX_CX_DX
    mov cfTmp, 1
    mov ah, 3Ch
    xor cx, cx                  ; normal attribute
    lea dx, outName
    int 21h
    jc co_e
    mov outHandle, ax
    mov outMade, 1
    mov cfTmp, 0
    jmp co_x
co_e:
    call SetDosErr
    cmp errCode, ERR_PATH
    je co_x
    cmp errCode, ERR_DENY
    je co_x
    mov errCode, ERR_NOCRT
co_x:
    REST_AX_CX_DX
    RET_CF
CreateOut endp

;-------------------------------------------------------------------------------
; CloseAll
; Purpose: close the input and the output if either handle is open.
; Inputs:  inHandle, outHandle
; Outputs: both handles set to INV_HND
; Changes: flags
;-------------------------------------------------------------------------------
CloseAll proc
    push ax
    push bx
    mov bx, inHandle
    cmp bx, INV_HND
    je ca1
    mov ah, 3Eh
    int 21h
    mov inHandle, INV_HND
ca1:
    mov bx, outHandle
    cmp bx, INV_HND
    je ca2
    mov ah, 3Eh
    int 21h
    mov outHandle, INV_HND
ca2:
    pop bx
    pop ax
    ret
CloseAll endp

;-------------------------------------------------------------------------------
; DelOut
; Purpose: delete the output file. The input file is not deleted.
; Inputs:  outName
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DelOut proc
    push ax
    push dx
    mov ah, 41h
    lea dx, outName
    int 21h
    pop dx
    pop ax
    ret
DelOut endp

;-------------------------------------------------------------------------------
; GetSize
; Purpose: file length of the open input, then seek back to the start.
; Inputs:  inHandle
; Outputs: fileLo/Hi and origLo/Hi. CF = 1 on error.
; Changes: flags
;-------------------------------------------------------------------------------
GetSize proc
    SAVE_AX_BX_CX_DX
    mov cfTmp, 1
    mov ah, 42h
    mov al, 2                   ; from end
    mov bx, inHandle
    xor cx, cx
    xor dx, dx
    int 21h
    jc gs_e
    mov fileLo, ax
    mov fileHi, dx
    mov origLo, ax
    mov origHi, dx
    mov ah, 42h
    mov al, 0                   ; back to the start
    mov bx, inHandle
    xor cx, cx
    xor dx, dx
    int 21h
    jc gs_e
    mov cfTmp, 0
    jmp gs_x
gs_e:
    call SetDosErr
    mov errCode, ERR_READ
gs_x:
    REST_AX_BX_CX_DX
    RET_CF
GetSize endp

;-------------------------------------------------------------------------------
; ReadBlk
; Purpose: read up to 1024 bytes into inBuf.
; Inputs:  inHandle
; Outputs: inLen = bytes read (0 = end of file). CF = 1 on error.
; Changes: flags
;-------------------------------------------------------------------------------
ReadBlk proc
    SAVE_AX_BX_CX_DX
    mov cfTmp, 1
    mov ah, 3Fh
    mov bx, inHandle
    mov cx, IN_SZ
    lea dx, inBuf
    int 21h
    jc rb_e
    mov inLen, ax
    mov cfTmp, 0
    jmp rb_x
rb_e:
    mov errCode, ERR_READ
rb_x:
    REST_AX_BX_CX_DX
    RET_CF
ReadBlk endp

;-------------------------------------------------------------------------------
; WriteRaw
; Purpose: write CX bytes at DS:DX to handle BX. Does not encrypt.
; Inputs:  BX handle, CX count, DS:DX buffer
; Outputs: CF = 1 and ERR_WRITE if the call fails or is short
; Changes: flags
;-------------------------------------------------------------------------------
WriteRaw proc
    SAVE_AX_BX_CX_DX
    mov wCnt, cx
    mov cfTmp, 1
    mov ah, 40h
    int 21h
    jc wr_e
    cmp ax, wCnt
    jne wr_e
    mov cfTmp, 0
    jmp wr_x
wr_e:
    mov errCode, ERR_WRITE
wr_x:
    REST_AX_BX_CX_DX
    RET_CF
WriteRaw endp

;-------------------------------------------------------------------------------
; PatchHdr
; Purpose: seek to byte 0 of the output and rewrite the 12-byte header.
; Inputs:  outHandle, hdrBuf
; Outputs: CF on failure
; Changes: flags
;-------------------------------------------------------------------------------
PatchHdr proc
    SAVE_AX_BX_CX_DX
    mov cfTmp, 1
    mov ah, 42h
    mov al, 0
    mov bx, outHandle
    xor cx, cx
    xor dx, dx
    int 21h
    jc ph_e
    mov cx, HDR_LEN
    lea dx, hdrBuf
    mov bx, outHandle
    call WriteRaw
    jc ph_x
    mov cfTmp, 0
    jmp ph_x
ph_e:
    mov errCode, ERR_WRITE
ph_x:
    REST_AX_BX_CX_DX
    RET_CF
PatchHdr endp

;-------------------------------------------------------------------------------
; OutExists
; Purpose: see if outName already names a file. A hit is closed immediately.
; Inputs:  outName
; Outputs: AL = 1 exists, 0 does not, 2 is some other DOS error (errCode set)
; Changes: AX, flags
;-------------------------------------------------------------------------------
OutExists proc
    push bx
    push dx
    mov ah, 3Dh
    mov al, 0
    lea dx, outName
    int 21h
    jc oe_cf
    mov bx, ax
    mov ah, 3Eh
    int 21h
    mov al, 1
    jmp oe_x
oe_cf:
    cmp ax, 2
    je oe_no
    cmp ax, 3
    je oe_no
    call SetDosErr
    mov al, 2
    jmp oe_x
oe_no:
    mov al, 0
oe_x:
    pop dx
    pop bx
    ret
OutExists endp

;-------------------------------------------------------------------------------
; AskOver
; Purpose: if the output exists, ask before we truncate it.
; Inputs:  outName
; Outputs: CF = 1 if the user says no, or if the existence test failed
; Changes: AX, flags
;-------------------------------------------------------------------------------
AskOver proc
    push ax
    push si
    mov cfTmp, 1
    call OutExists
    cmp al, 2
    je ao_x
    cmp al, 0
    jne ao_ask
    mov cfTmp, 0
    jmp ao_x
ao_ask:
    lea si, mOver
    mov al, MB_ASK
    call MessageBox
    cmp al, 1
    jne ao_no
    mov cfTmp, 0
    jmp ao_x
ao_no:
    mov errCode, ERR_CANCEL
ao_x:
    pop si
    pop ax
    RET_CF
AskOver endp

;-------------------------------------------------------------------------------
; ClrPwd
; Purpose: wipe the password buffers after we are done with them.
; Inputs:  none
; Outputs: password, pwd2, pwdLen, pwdHash cleared
; Changes: flags
;-------------------------------------------------------------------------------
ClrPwd proc
    push cx
    push di
    lea di, password
    mov cx, 16
    call ClrBuf
    lea di, pwd2
    mov cx, 16
    call ClrBuf
    mov pwdLen, 0
    mov pwdHash, 0
    pop di
    pop cx
    ret
ClrPwd endp

;===============================================================================
; STAGE 2  CIPHER
; Rolling XOR. k = password[keyIndex], pos = low byte of the stream position.
;   encrypt: c = ((p XOR k) + pos) AND 0FFh
;   decrypt: p = ((c - pos) AND 0FFh) XOR k
; keyIndex and posByte advance once per payload byte and wrap on their own.
; They are reset at the start of each file and are NOT applied to the header.
;===============================================================================

;-------------------------------------------------------------------------------
; CryReset
; Purpose: start the key and the position at zero for a new file.
; Inputs:  none
; Outputs: keyIdx, posByte
; Changes: flags
;-------------------------------------------------------------------------------
CryReset proc
    mov keyIdx, 0
    mov posByte, 0
    ret
CryReset endp

;-------------------------------------------------------------------------------
; HashPwd
; Purpose: 16-bit password check value.
;          h = 5A3Ch; for each byte: h = ROL(h,3); h = h XOR byte; h = h + 1F3Dh.
;          ROL by 3 uses CL, which is the only legal form on an 8086.
; Inputs:  password, pwdLen
; Outputs: AX = hash, also stored in pwdHash
; Changes: AX, flags
;-------------------------------------------------------------------------------
HashPwd proc
    SAVE_BX_CX_SI
    mov ax, HASH_INIT
    mov cl, pwdLen
    xor ch, ch
    lea si, password
    jcxz hp_x
hp_l:
    push cx
    mov cl, 3
    rol ax, cl
    pop cx
    mov bl, [si]
    xor bh, bh
    xor ax, bx
    add ax, HASH_ADD
    inc si
    loop hp_l
hp_x:
    mov pwdHash, ax
    REST_BX_CX_SI
    ret
HashPwd endp

;-------------------------------------------------------------------------------
; EncBuf
; Purpose: encrypt CX bytes of outBuf in place. STAGE 2, used by FlushOut.
; Inputs:  CX = count, password, pwdLen, keyIdx, posByte
; Outputs: buffer and cipher state updated
; Changes: flags
;-------------------------------------------------------------------------------
EncBuf proc
    SAVE_AX_BX_CX_SI_DI
    cmp cx, 0
    je en_x
    cmp pwdLen, 0
    je en_x
    lea si, outBuf
en_l:
    mov al, [si]
    mov bl, keyIdx
    xor bh, bh
    lea di, password
    add di, bx
    mov ah, [di]
    xor al, ah
    add al, posByte
    mov [si], al
    inc posByte
    mov al, keyIdx
    inc al
    cmp al, pwdLen
    jb en_w
    xor al, al
en_w:
    mov keyIdx, al
    inc si
    dec cx
    jnz en_l
en_x:
    REST_AX_BX_CX_SI_DI
    ret
EncBuf endp

;-------------------------------------------------------------------------------
; DecBuf
; Purpose: decrypt CX bytes of inBuf in place, right after a read. STAGE 2.
; Inputs:  CX = count
; Outputs: inBuf and cipher state
; Changes: flags
;-------------------------------------------------------------------------------
DecBuf proc
    SAVE_AX_BX_CX_SI_DI
    cmp cx, 0
    je de_x
    cmp pwdLen, 0
    je de_x
    lea si, inBuf
de_l:
    mov al, [si]
    sub al, posByte
    mov bl, keyIdx
    xor bh, bh
    lea di, password
    add di, bx
    mov ah, [di]
    xor al, ah
    mov [si], al
    inc posByte
    mov al, keyIdx
    inc al
    cmp al, pwdLen
    jb de_w
    xor al, al
de_w:
    mov keyIdx, al
    inc si
    dec cx
    jnz de_l
de_x:
    REST_AX_BX_CX_SI_DI
    ret
DecBuf endp

;===============================================================================
; STAGE 1 output path, shared by copy, RLE and cipher.
; EmitByte stores one payload byte. When outPos passes 3800 it flushes first,
; so a 255-byte RLE expansion still fits in the 4096-byte buffer.
; FlushOut optionally encrypts, then writes. The header never goes through here.
;===============================================================================

;-------------------------------------------------------------------------------
; FlushOut
; Purpose: encrypt (if requested) and write outBuf, then reset outPos.
; Inputs:  outPos, doEncOut, outHandle
; Outputs: outLo/Hi increased. CF = 1 on a short or failed write.
; Changes: flags
;-------------------------------------------------------------------------------
FlushOut proc
    SAVE_AX_BX_CX_DX
    mov cfTmp, 0
    cmp outPos, 0
    je fo_x
    cmp outPos, OUT_SZ
    jbe fo_n
    mov errCode, ERR_WRITE
    mov cfTmp, 1
    jmp fo_x
fo_n:
    cmp doEncOut, 1
    jne fo_w
    mov cx, outPos
    call EncBuf                 ; STAGE 2
fo_w:
    mov cx, outPos
    lea dx, outBuf
    mov bx, outHandle
    call WriteRaw
    jc fo_bad
    mov ax, outPos
    add outLo, ax
    adc outHi, 0
    mov outPos, 0
    mov cfTmp, 0
    jmp fo_x
fo_bad:
    mov cfTmp, 1
fo_x:
    REST_AX_BX_CX_DX
    RET_CF
FlushOut endp

;-------------------------------------------------------------------------------
; EmitByte
; Purpose: append AL to the output buffer, flushing and range-checking first.
; Inputs:  AL = byte, doLimit, outPos, orig size when limiting
; Outputs: CF = 1 on write error or if a restore would pass the original size
; Changes: flags. AL is preserved.
;-------------------------------------------------------------------------------
EmitByte proc
    SAVE_AX_BX_CX_DX_SI
    mov bl, al
    mov cfTmp, 0
    cmp doLimit, 1
    jne eb_room
    mov ax, outLo
    mov dx, outHi
    add ax, outPos
    adc dx, 0
    add ax, 1
    adc dx, 0
    cmp dx, origHi
    ja eb_big
    jb eb_room
    cmp ax, origLo
    jbe eb_room
eb_big:
    mov errCode, ERR_DMG
    mov cfTmp, 1
    jmp eb_x
eb_room:
    mov ax, outPos
    cmp ax, OUT_LIM
    jbe eb_st
    call FlushOut
    jc eb_bad
eb_st:
    lea si, outBuf
    add si, outPos
    mov [si], bl
    inc outPos
    mov cfTmp, 0
    jmp eb_x
eb_bad:
    mov cfTmp, 1
eb_x:
    REST_AX_BX_CX_DX_SI
    RET_CF
EmitByte endp

;-------------------------------------------------------------------------------
; CopyBlk
; Purpose: STAGE 1 plain copy of inBuf into the output stream.
; Inputs:  inLen, inBuf
; Outputs: CF on failure
; Changes: flags
;-------------------------------------------------------------------------------
CopyBlk proc
    SAVE_AX_CX_SI
    mov cfTmp, 0
    mov cx, inLen
    lea si, inBuf
    cmp cx, 0
    je cb_x
cb_l:
    mov al, [si]
    inc si
    call EmitByte
    jc cb_bad
    dec cx
    jnz cb_l
    jmp cb_x
cb_bad:
    mov cfTmp, 1
cb_x:
    REST_AX_CX_SI
    RET_CF
CopyBlk endp

;===============================================================================
; STAGE 3  RLE
; Marker byte is 0DBh.
;   run of 4..255 identical non-marker bytes -> marker, count, byte
;   any run of 1..255 marker bytes           -> marker, count, marker
;   shorter non-marker runs are copied as themselves
;   a run longer than 255 is split
; The encoder keeps encByt/encCnt across reads and flushes the tail at EOF.
; The decoder is a 3-state machine so a code may be split across two reads.
;===============================================================================

;-------------------------------------------------------------------------------
; RleReset
; Purpose: clear encoder carry and decoder state for a new file.
; Inputs:  none
; Outputs: enc*, dec*
; Changes: flags
;-------------------------------------------------------------------------------
RleReset proc
    mov encCnt, 0
    mov encByt, 0
    mov decSta, 0
    mov decCnt, 0
    mov decByt, 0
    ret
RleReset endp

;-------------------------------------------------------------------------------
; RleFlush
; Purpose: emit the pending run, then set encCnt back to 0.
; Inputs:  encByt, encCnt
; Outputs: CF = 1 if EmitByte fails
; Changes: flags
;-------------------------------------------------------------------------------
RleFlush proc
    push ax
    push cx
    mov cfTmp, 0
    cmp encCnt, 0
    je rf_x
    mov al, encByt
    cmp al, RLE_MARK
    je rf_mk
    cmp encCnt, RLE_MIN
    jae rf_cd
    mov cl, encCnt
    xor ch, ch
rf_lit:
    mov al, encByt
    call EmitByte
    jc rf_bad
    loop rf_lit
    jmp rf_clr
rf_cd:
    mov al, RLE_MARK
    call EmitByte
    jc rf_bad
    mov al, encCnt
    call EmitByte
    jc rf_bad
    mov al, encByt
    call EmitByte
    jc rf_bad
    jmp rf_clr
rf_mk:
    mov al, RLE_MARK
    call EmitByte
    jc rf_bad
    mov al, encCnt
    call EmitByte
    jc rf_bad
    mov al, RLE_MARK
    call EmitByte
    jc rf_bad
rf_clr:
    mov encCnt, 0
    mov cfTmp, 0
    jmp rf_x
rf_bad:
    mov cfTmp, 1
rf_x:
    pop cx
    pop ax
    RET_CF
RleFlush endp

;-------------------------------------------------------------------------------
; RleEnc
; Purpose: fold inLen bytes from inBuf into the running RLE encoder.
; Inputs:  inBuf, inLen, encByt, encCnt
; Outputs: CF on failure. The pending run is NOT flushed here (the caller
;          flushes once, at end of file).
; Changes: flags
;-------------------------------------------------------------------------------
RleEnc proc
    SAVE_AX_CX_SI
    mov cfTmp, 0
    mov cx, inLen
    lea si, inBuf
    cmp cx, 0
    je re_x
re_l:
    mov al, [si]
    inc si
    cmp encCnt, 0
    je re_new
    cmp al, encByt
    jne re_fl
    cmp encCnt, 255
    je re_fl
    inc encCnt
    jmp re_nx
re_new:
    mov encByt, al
    mov encCnt, 1
    jmp re_nx
re_fl:
    push ax
    push cx
    push si
    call RleFlush
    pop si
    pop cx
    pop ax
    jc re_bad
    mov encByt, al
    mov encCnt, 1
re_nx:
    dec cx
    jz re_x
    jmp re_l
re_bad:
    mov cfTmp, 1
re_x:
    REST_AX_CX_SI
    RET_CF
RleEnc endp

;-------------------------------------------------------------------------------
; RleDec
; Purpose: decode inLen bytes. State is kept for the next block.
;          A count of 0 is illegal and marks the file damaged.
; Inputs:  inBuf, inLen, decSta, decCnt
; Outputs: CF = 1 on damage or write error
; Changes: flags
;-------------------------------------------------------------------------------
RleDec proc
    SAVE_AX_BX_CX_DX_SI
    mov cfTmp, 0
    mov cx, inLen
    lea si, inBuf
    cmp cx, 0
    FAR_IF_E rd_x
rd_l:
    mov al, [si]
    inc si
    mov bl, decSta
    cmp bl, 0
    je rd_s0
    cmp bl, 1
    jne rd_s2
    jmp rd_s1
rd_s2:
    mov decByt, al
    mov dl, decCnt
    cmp dl, 0
    jne rd_rep
    mov errCode, ERR_DMG
    mov cfTmp, 1
    jmp rd_x
rd_rep:
    mov al, decByt
    call EmitByte
    jc rd_bad
    dec dl
    jnz rd_rep
    mov decSta, 0
    jmp rd_nx
rd_s0:
    cmp al, RLE_MARK
    je rd_t1
    call EmitByte
    jc rd_bad
    jmp rd_nx
rd_t1:
    mov decSta, 1
    jmp rd_nx
rd_s1:
    cmp al, 0
    jne rd_gc
    mov errCode, ERR_DMG
    mov cfTmp, 1
    jmp rd_x
rd_gc:
    mov decCnt, al
    mov decSta, 2
rd_nx:
    dec cx
    jz rd_x
    jmp rd_l
rd_bad:
    mov cfTmp, 1
rd_x:
    REST_AX_BX_CX_DX_SI
    RET_CF
RleDec endp

;===============================================================================
; PIPELINE AND MAIN LOGIC
;===============================================================================

;-------------------------------------------------------------------------------
; FailClean
; Purpose: close both handles, delete a partial output, show the error.
;          ERR_CANCEL is silent (the user already backed out).
;          ERR_DMG opens the result dialog so the sizes are visible.
; Inputs:  errCode, outMade, handles
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
FailClean proc
    push ax
    push si
    call CloseAll
    cmp outMade, 1
    jne fc1
    call DelOut
    mov outMade, 0
fc1:
    call ClrPwd
    cmp errCode, ERR_CANCEL
    je fc_x
    cmp errCode, ERR_DMG
    jne fc2
    call ResultDlg
    jmp fc_x
fc2:
    call ErrText
    mov al, MB_ERR
    call MessageBox
fc_x:
    pop si
    pop ax
    ret
FailClean endp

;-------------------------------------------------------------------------------
; DC_Run
; Purpose: STAGE 1 copy, STAGE 2 encrypt-on-flush, STAGE 3 RLE encode.
;          STAGE 4 is the same loop with both doEncode and doEncOut set.
; Inputs:  flags, open handles, orig size
; Outputs: CF = 0 after a successful result dialog
; Changes: flags
;-------------------------------------------------------------------------------
DC_Run proc
    SAVE_AX_BX_CX_DX
    mov cfTmp, 1
    mov doLimit, 0
    mov doDecIn, 0
    mov doDecode, 0
    mov outLo, 0
    mov outHi, 0
    mov outPos, 0
    mov procLo, 0
    mov procHi, 0
    lea di, hdrBuf
    mov cx, HDR_LEN
    call ClrBuf
    mov cx, HDR_LEN
    mov bx, outHandle
    lea dx, hdrBuf
    call WriteRaw               ; placeholder, patched at the end
    FAR_IF_C dcr_x
    mov ax, HDR_LEN
    add outLo, ax
    adc outHi, 0
    call SaveExt
    call RleReset
    call CryReset
    call ProgOpen
    call UpdProg
dcr_rd:
    call ReadBlk
    jc dcr_x
    cmp inLen, 0
    je dcr_eof
    mov ax, inLen
    add procLo, ax
    adc procHi, 0
    cmp doEncode, 1
    jne dcr_cp
    call RleEnc                 ; STAGE 3
    jc dcr_x
    jmp dcr_up
dcr_cp:
    call CopyBlk                ; STAGE 1
    jc dcr_x
dcr_up:
    call UpdProg
    jmp dcr_rd
dcr_eof:
    cmp doEncode, 1
    jne dcr_fl
    call RleFlush
    jc dcr_x
dcr_fl:
    call FlushOut               ; STAGE 2 encrypts here when doEncOut = 1
    jc dcr_x
    mov ax, 100
    call HideMouse
    call ProgressBar
    call ShowMouse
    call BuildHdr
    call PatchHdr
    jc dcr_x
    call CloseAll
    mov outMade, 0
    call ClrPwd
    mov errCode, 0
    call ResultDlg
    mov cfTmp, 0
dcr_x:
    REST_AX_BX_CX_DX
    RET_CF
DC_Run endp

;-------------------------------------------------------------------------------
; DoCreate
; Purpose: compress, encrypt, or both. Names first, then password, then files.
; Inputs:  curOp, doEncode, doEncOut, fdTitle, actPtr
; Outputs: CF = 1 if the operation did not finish
; Changes: flags
;-------------------------------------------------------------------------------
DoCreate proc
    push ax
    mov errCode, 0
    mov outMade, 0
    mov inHandle, INV_HND
    mov outHandle, INV_HND
    mov cfTmp, 1
    mov fdMode, FD_BOTH
    call FileDlg
    jc dc_fail
    call OpenIn
    jc dc_fail
    call GetSize
    jc dc_fail
    cmp doEncOut, 1
    jne dc_ov
    mov pwdMode, 1
    call PwdDlg
    jc dc_fail
    call HashPwd                ; STAGE 2 hash, checked again on decrypt
dc_ov:
    lea si, inName
    lea di, outName
    call StrEqI                 ; refuse before AskOver opens the name
    cmp al, 1
    jne dc_ask
    mov errCode, ERR_SAME
    jmp dc_fail
dc_ask:
    call AskOver
    jc dc_fail
dc_mk:
    call CreateOut
    jc dc_fail
    call DC_Run                 ; STAGE 1 + 2 + 3 + 4
    jc dc_fail
    mov cfTmp, 0
    jmp dc_x
dc_fail:
    call FailClean
    mov cfTmp, 1
dc_x:
    pop ax
    RET_CF
DoCreate endp

;-------------------------------------------------------------------------------
; SetAct
; Purpose: choose the "what was undone" sentence from the header flags.
; Inputs:  hdrFlags
; Outputs: actPtr
; Changes: flags
;-------------------------------------------------------------------------------
SetAct proc
    push ax
    mov al, hdrFlags
    and al, 3
    cmp al, 3
    jne sa1
    lea ax, mActBR
    jmp sa_s
sa1:
    cmp al, FLAG_ENC
    jne sa2
    lea ax, mActU
    jmp sa_s
sa2:
    cmp al, FLAG_RLE
    jne sa3
    lea ax, mActD
    jmp sa_s
sa3:
    lea ax, mActX
sa_s:
    mov actPtr, ax
    pop ax
    ret
SetAct endp

;-------------------------------------------------------------------------------
; RS_Head
; Purpose: require a 12-byte SecureZip header and load size + flags from it.
; Inputs:  open input, fileLo/Hi
; Outputs: hdrFlags, origLo/Hi (replaced by the size stored in the header)
; Changes: flags
;-------------------------------------------------------------------------------
RS_Head proc
    SAVE_AX_BX_CX_DX_SI
    mov cfTmp, 1
    mov ax, fileHi
    or ax, ax
    jnz rh_big
    mov ax, fileLo
    cmp ax, HDR_LEN
    jae rh_big
    mov errCode, ERR_SMALL
    jmp rh_x
rh_big:
    mov ah, 3Fh
    mov bx, inHandle
    mov cx, HDR_LEN
    lea dx, hdrBuf
    int 21h
    jc rh_rd
    cmp ax, HDR_LEN
    je rh_mag
    mov errCode, ERR_SMALL
    jmp rh_x
rh_rd:
    mov errCode, ERR_READ
    jmp rh_x
rh_mag:
    lea si, hdrBuf
    cmp byte ptr [si], MAGIC_S
    jne rh_bad
    cmp byte ptr [si+1], MAGIC_Z
    jne rh_bad
    mov al, [si+2]
    mov hdrFlags, al
    mov ax, [si+8]
    mov origLo, ax
    mov ax, [si+10]
    mov origHi, ax
    mov cfTmp, 0
    jmp rh_x
rh_bad:
    mov errCode, ERR_MAGIC
rh_x:
    REST_AX_BX_CX_DX_SI
    RET_CF
RS_Head endp

;-------------------------------------------------------------------------------
; RS_Pwd
; Purpose: if the file is encrypted, check the password BEFORE any payload byte.
;          Three wrong answers cancel. Esc cancels at once.
; Inputs:  hdrFlags, hdrBuf hash word
; Outputs: CF = 0 if no password is required or the hash matched
; Changes: flags
;-------------------------------------------------------------------------------
RS_Pwd proc
    SAVE_AX_BX_SI
    mov cfTmp, 0
    mov al, hdrFlags
    test al, FLAG_ENC
    jz rp_x
    mov tries, 3
rp_l:
    mov pwdMode, 0
    call PwdDlg
    jc rp_can
    call HashPwd
    lea si, hdrBuf
    mov bx, [si+3]
    cmp ax, bx
    je rp_x
    dec tries
    jz rp_stop
    lea si, mBadPw
    mov al, MB_ERR
    call MessageBox
    jmp rp_l
rp_stop:
    lea si, mPwStop
    mov al, MB_ERR
    call MessageBox
    mov errCode, ERR_CANCEL     ; message already shown
    mov cfTmp, 1
    jmp rp_x
rp_can:
    mov cfTmp, 1
rp_x:
    REST_AX_BX_SI
    RET_CF
RS_Pwd endp

;-------------------------------------------------------------------------------
; RS_Run
; Purpose: decrypt first (if needed), then RLE-decode or copy.
;          Afterwards the number of bytes written must equal the header size.
; Inputs:  open files, header, password already checked
; Outputs: CF = 0 on a verified restore
; Changes: flags
;-------------------------------------------------------------------------------
RS_Run proc
    SAVE_AX_BX_CX_DX
    mov cfTmp, 1
    mov doEncode, 0
    mov doEncOut, 0
    mov doLimit, 1
    mov doDecode, 0
    mov doDecIn, 0
    mov al, hdrFlags
    test al, FLAG_RLE
    jz rr1
    mov doDecode, 1
rr1:
    test al, FLAG_ENC
    jz rr2
    mov doDecIn, 1
rr2:
    call SetAct
    call RleReset
    call CryReset
    mov outPos, 0
    mov outLo, 0
    mov outHi, 0
    mov ax, HDR_LEN
    mov procLo, ax              ; the header has already been consumed
    mov procHi, 0
    call ProgOpen
    call UpdProg
rr_rd:
    call ReadBlk
    FAR_IF_C rr_x
    cmp inLen, 0
    je rr_eof
    mov ax, inLen
    add procLo, ax
    adc procHi, 0
    cmp doDecIn, 1
    jne rr_body
    mov cx, inLen
    call DecBuf                 ; STAGE 2, before RLE sees the bytes
rr_body:
    cmp doDecode, 1
    jne rr_cp
    call RleDec                 ; STAGE 3
    jc rr_x
    jmp rr_up
rr_cp:
    call CopyBlk
    jc rr_x
rr_up:
    call UpdProg
    jmp rr_rd
rr_eof:
    cmp doDecode, 1
    jne rr_fl
    cmp decSta, 0
    je rr_fl
    mov errCode, ERR_DMG        ; a code was cut off at end of file
    mov cfTmp, 1
    jmp rr_x
rr_fl:
    call FlushOut
    jc rr_x
    mov ax, outLo
    mov dx, outHi
    mov bx, origLo
    mov cx, origHi
    call Cmp32
    je rr_ok
    mov errCode, ERR_DMG
    mov cfTmp, 1
    jmp rr_x
rr_ok:
    mov ax, 100
    call HideMouse
    call ProgressBar
    call ShowMouse
    call CloseAll
    mov outMade, 0
    call ClrPwd
    mov errCode, 0
    call ResultDlg
    mov cfTmp, 0
rr_x:
    REST_AX_BX_CX_DX
    RET_CF
RS_Run endp

;-------------------------------------------------------------------------------
; DoRestore
; Purpose: Decompress and Decrypt both come here. The header decides the work.
; Inputs:  none
; Outputs: CF = 1 if the restore did not finish
; Changes: flags
;-------------------------------------------------------------------------------
DoRestore proc
    push ax
    mov errCode, 0
    mov outMade, 0
    mov inHandle, INV_HND
    mov outHandle, INV_HND
    mov cfTmp, 1
    mov fdMode, FD_IN
    lea ax, tRest
    mov fdTitle, ax
    call FileDlg
    jc dr_fail
    call OpenIn
    jc dr_fail
    call GetSize
    jc dr_fail
    call RS_Head
    jc dr_fail
    call RS_Pwd
    jc dr_fail
    call PrepExt
    mov sgKind, 3
    call Suggest
    mov outTouch, 1            ; do not let the output dialog rebuild the name
    mov fdMode, FD_OUT
    lea ax, tOut
    mov fdTitle, ax
    call FileDlg
    jc dr_fail
    lea si, inName
    lea di, outName
    call StrEqI
    cmp al, 1
    jne dr_ask
    mov errCode, ERR_SAME
    jmp dr_fail
dr_ask:
    call AskOver
    jc dr_fail
dr_mk:
    call CreateOut
    jc dr_fail
    call RS_Run                 ; STAGE 2 then STAGE 3, or a plain copy
    jc dr_fail
    mov cfTmp, 0
    jmp dr_x
dr_fail:
    call FailClean
    mov cfTmp, 1
dr_x:
    pop ax
    RET_CF
DoRestore endp

;-------------------------------------------------------------------------------
; DoOp
; Purpose: set the pipeline switches for the menu choice and run it.
; Inputs:  curOp
; Outputs: none
; Changes: flags
;-------------------------------------------------------------------------------
DoOp proc
    push ax
    mov al, curOp
    cmp al, OP_COMP
    jne do2
    mov doEncode, 1
    mov doEncOut, 0
    mov doLimit, 0
    lea ax, mActC
    mov actPtr, ax
    lea ax, tComp
    mov fdTitle, ax
    call DoCreate               ; STAGE 3
    jmp dox
do2:
    cmp al, OP_ENC
    jne do3
    mov doEncode, 0
    mov doEncOut, 1
    mov doLimit, 0
    lea ax, mActE
    mov actPtr, ax
    lea ax, tEncT
    mov fdTitle, ax
    call DoCreate               ; STAGE 1 copy + STAGE 2 encrypt
    jmp dox
do3:
    cmp al, OP_BOTH
    jne do4
    mov doEncode, 1
    mov doEncOut, 1
    mov doLimit, 0
    lea ax, mActB
    mov actPtr, ax
    lea ax, tBoth
    mov fdTitle, ax
    call DoCreate               ; STAGE 4: compress, then encrypt on flush
    jmp dox
do4:
    mov doEncode, 0
    mov doEncOut, 0
    mov doLimit, 1
    call DoRestore              ; menu 2 and menu 4
dox:
    pop ax
    ret
DoOp endp

;-------------------------------------------------------------------------------
; ApplySel
; Purpose: move the green button from the old selection to AL.
; Inputs:  AL = new index 0..5
; Outputs: selIdx
; Changes: flags
;-------------------------------------------------------------------------------
ApplySel proc
    push ax
    push bx
    mov bl, selIdx
    cmp al, bl
    je ap_x
    mov bh, al
    mov selIdx, al
    call HideMouse
    mov al, bl
    call DrawOne
    mov al, bh
    call DrawOne
    call ShowMouse
ap_x:
    pop bx
    pop ax
    ret
ApplySel endp

;-------------------------------------------------------------------------------
; RunSel
; Purpose: activate the selected main-menu button.
; Inputs:  selIdx
; Outputs: wantExit = 1 if Exit was chosen
; Changes: flags
;-------------------------------------------------------------------------------
RunSel proc
    SAVE_AX_BX_SI
    mov al, selIdx
    xor ah, ah
    mov bl, BTN_Z
    mul bl
    lea si, btnRC
    add si, ax
    mov al, [si+3]              ; id
    cmp al, OP_EXIT
    jne rs_do
    mov wantExit, 1
    jmp rs_x
rs_do:
    mov curOp, al
    call DoOp
rs_x:
    REST_AX_BX_SI
    ret
RunSel endp

;-------------------------------------------------------------------------------
; MainLoop
; Purpose: keyboard and mouse on the six-button window.
; Inputs:  none
; Outputs: returns when the user exits
; Changes: flags
;-------------------------------------------------------------------------------
MainLoop proc
    push ax
    push bx
    mov selIdx, 0
    mov wantExit, 0
ml_draw:
    cmp wantExit, 1
    FAR_IF_E ml_bye
    call DrawMain
ml_ev:
    cmp wantExit, 1
    FAR_IF_E ml_bye
    call WaitEvent
    cmp ax, EV_CLICK
    jne ml_key
    call HitBtn
    jnc ml_ev
    call ApplySel
    call RunSel
    jmp ml_draw
ml_key:
    mov ax, bx
    cmp al, KEY_ESC
    jne ml_k1
    jmp ml_bye
ml_k1:
    cmp al, KEY_ENTER
    jne ml_k2
    call RunSel
    jmp ml_draw
ml_k2:
    cmp al, KEY_TAB
    jne ml_k3
    mov al, selIdx
    inc al
    cmp al, BTN_N
    FAR_IF_B ml_set
    xor al, al
    jmp ml_set
ml_k3:
    cmp al, '1'
    jb ml_sc
    cmp al, '6'
    ja ml_sc
    sub al, '1'
    call ApplySel
    call RunSel
    jmp ml_draw
ml_sc:
    mov al, selIdx
    cmp ah, SCAN_UP
    jne ml_d
    cmp al, 2
    FAR_IF_B ml_ev
    sub al, 2
    jmp ml_set
ml_d:
    cmp ah, SCAN_DN
    jne ml_l
    cmp al, 4
    FAR_IF_AE ml_ev
    add al, 2
    jmp ml_set
ml_l:
    cmp ah, SCAN_LT
    jne ml_r
    test al, 1
    FAR_IF_Z ml_ev
    dec al
    jmp ml_set
ml_r:
    cmp ah, SCAN_RT
    jne ml_b
    test al, 1
    FAR_IF_NZ ml_ev
    inc al
    jmp ml_set
ml_b:
    cmp ah, SCAN_STAB
    FAR_IF_NE ml_ev
    cmp al, 0
    jne ml_bd
    mov al, 5
    jmp ml_set
ml_bd:
    dec al
ml_set:
    call ApplySel
    jmp ml_ev
ml_bye:
    pop bx
    pop ax
    ret
MainLoop endp

end start
