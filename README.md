# SecureZip v1.0

Text-mode DOS utility that compresses (run-length encoding) and encrypts any file. Written for EMU8086 in the original 8086 instruction set, in one file: `SECUREZIP.ASM`.

The same source is ordinary MASM-style code (`.model small`), so it can be built with MASM or TASM and run under DOSBox.

This is a teaching project for Computer Organization and Assembly Language (COAL). The cipher is not secure. Do not use it for real secrets.

## Screenshots

Main menu in EMU8086:

![SecureZip main menu](report_shots/01_main_menu.png)

Compress dialog:

![Compress dialog](report_shots/02_compress_dialog.png)

Manual tests are in `TESTING.md`.

## Open, assemble, and run in EMU8086

1. Start EMU8086.
2. **File → Open** and choose `SECUREZIP.ASM`.
3. Click **Emulate** (the compile-and-run button). EMU8086 assembles the file and opens it in the emulator.
4. If a message asks you to save the executable, accept the default name `SECUREZIP.exe`.

There are no `include` files. If EMU8086 reports a path error, you opened a copy that still has an `include` line — this source does not use one.

### Where to put test files

EMU8086 does not see your real hard disk. It has a virtual drive `C:`.

- Put test files in the virtual C: folder, usually:

  `C:\emu8086\vdrive\c\`

  (Some installs use `C:\emu8086\MyBuild\` or the folder you set under **File → Emulator options**. If a name is "not found", look for the `vdrive\c` folder next to `emu8086.exe`.)

- In the program, type the name the emulator expects:
  - `TEST.TXT` or `C:\TEST.TXT` both work when the file is in the virtual C: root.
  - Use short **8.3** names (`REPORT.TXT`, not `my long report.txt`). The suggestion box keeps an 8-character base and a 3-character extension.
  - The input field accepts up to 46 characters, so `C:\DATA\NOTE.TXT` is fine if that folder exists in the virtual drive.

Output files are written to the same virtual drive. After the program exits you can open that folder in Windows and inspect them.

### MASM or TASM + DOSBox

From a DOS prompt in the folder that contains the source:

```
masm securezip.asm;
link securezip.obj;
```

or

```
tasm securezip.asm
tlink securezip.obj
```

In DOSBox, `mount c` the folder that holds `SECUREZIP.EXE` and your test files, then:

```
c:
securezip
```

Type file names the same way (`TEST.TXT` or `C:\TEST.TXT`).

## What the program does

The main window is **SecureZip v1.0**. Six buttons:

| Key | Operation | What it writes |
|-----|-----------|----------------|
| 1 | Compress | RLE payload, extension `.SZP` |
| 2 | Decompress | Undoes whatever the header says |
| 3 | Encrypt | Rolling-XOR payload, extension `.ENC` |
| 4 | Decrypt | Undoes whatever the header says |
| 5 | Compress+Encrypt | RLE, then encrypt the RLE bytes. Extension `.SZP` |
| 6 | Exit | Restores text mode and returns to DOS |

Decompress and Decrypt are the same restore path. The header flags decide the work (decrypt first, then decompress). The result dialog says what was undone.

Compress always runs before encrypt. A file that gets larger is still written; the result dialog adds **Warning: compressed output is larger.**

## Controls

Main window:

- **Left / Right / Up / Down** or **Tab** / **Shift+Tab** move the green button.
- **Enter** runs it. Keys **1** through **6** jump to that item and run it.
- **Esc** exits.
- If a mouse driver answers `INT 33h`, a left click runs the button under the pointer. The click position is the pixel coordinate divided by 8. If no driver is installed (normal in EMU8086), the status line says **Ready (keyboard only)** and every feature still works from the keyboard.

File dialog:

- Type the name at the end of the field, or move the caret with Left/Right.
- **Backspace** deletes before the caret. **Delete** removes the character on the caret.
- **Tab** moves to the next field. Leaving the input name fills in a suggested output name until you edit that name yourself.
- **Enter** on the input name moves to the output name. **Enter** on the output name, or on **OK**, starts the operation.
- **Esc** or **Cancel** returns to the main window. The input file is never modified.

Password dialog (encrypt asks twice; decrypt asks once):

- Characters are shown as `*`. Length 1 to 15. The check is case-sensitive.
- Encrypt rejects a second entry that does not match the first.
- Decrypt allows **3** wrong passwords, then cancels without writing an output file.

Other dialogs: **Enter** or **Esc** dismisses a message. A Yes/No box also accepts **Y** and **N**.

## File format

Every file this program creates starts with a **12-byte header**. The header is never encrypted.

| Offset | Size | Meaning |
|--------|------|---------|
| 0 | 2 | Magic bytes `S` `Z` |
| 2 | 1 | Flags. Bit 0 = compressed, bit 1 = encrypted |
| 3 | 2 | Password check, 16-bit, little-endian. `0` if not encrypted |
| 5 | 3 | Original extension, space-padded (`TXT`, `C  `, or three spaces) |
| 8 | 4 | Original file size, 32-bit, little-endian |

The payload follows. The header is written first as 12 zero bytes and patched with `INT 21h` function `42h` when the final values are known.

Processing order when creating a file: compress (if requested), then encrypt the bytes that are about to be written. Restoring does the opposite: decrypt the bytes just read, then decompress.

### RLE

Marker byte is `DB` hex (`0DBh`).

- A run of 4 to 255 identical bytes, other than the marker, is stored as `DB`, count, byte.
- Any run of 1 to 255 marker bytes is stored as `DB`, count, `DB`.
- Shorter ordinary runs are copied as themselves.
- A run longer than 255 is split into several codes.
- The encoder remembers the current byte and count across the 1024-byte reads, and flushes the last run at the end of the file.
- The decoder is a 3-state machine (normal / need count / need data byte) so a code may start in one read and finish in the next.

### Password check

```
h = 5A3Ch
for each character:
    h = ROL(h, 3)      ; rotate is by CL, as required on an 8086
    h = h XOR character
    h = h + 1F3Dh
```

Example: the password `A` hashes to `F0E0` hex. Decrypt hashes the password you type and compares it with the header **before** it reads any payload byte.

### Cipher

For each payload byte, `k` is the next password character (wrapping) and `pos` is the low byte of the stream position, starting at 0:

- encrypt: `c = ((p XOR k) + pos) AND 0FFh`
- decrypt: `p = ((c - pos) AND 0FFh) XOR k`

`k` and `pos` continue from one 1024-byte block to the next and are reset for each new file. Encryption is applied inside the output flush. Decryption is applied to an input block immediately after it is read.

## Errors

On any failure the program closes both handles, deletes the unfinished output, shows a message, and returns to the main window. It never writes the input file.

| Situation | Message |
|-----------|---------|
| Input missing | Input file not found. |
| Cannot create the output | Cannot create the output file. |
| Both names are the same text | Input and output names are the same. |
| Output already exists | Output file exists. Overwrite? (Yes/No) |
| Wrong password | Wrong password. After 3 failures: Wrong password. Decrypt cancelled. |
| Magic is not `SZ` | Not a SecureZip file. |
| Shorter than 12 bytes | File is too small to be a SecureZip file. |
| Restored length does not match the header, or an RLE code is cut off | File is damaged. |
| Short or failed write | Disk full or write error. |
| Empty input on compress or encrypt | Succeeds. The output is a 12-byte header and the result says the percent is n/a. |

Choosing **Yes** to overwrite truncates the old output immediately. If the operation then fails, that file is deleted so a half-written archive is not left behind.

## Assumptions and known limits

- The rolling XOR is a teaching cipher. It is not secure. Do not use it for real secrets.
- Names are DOS 8.3. The suggested base name is cut to 8 characters and the stored extension to 3 (`HTML` is saved as `HTM`). A restored name is the archive's base name plus the extension from the header, so `MYDOCUMENT.TXT` comes back as `MYDOCUME.TXT` unless you type a different output name.
- "Same file" is a case-insensitive text compare. `TEST.TXT` and `C:\TEST.TXT` are treated as different strings even when they are the same file.
- This RLE only shrinks data that has runs of 4 or more identical bytes (or runs of the marker byte). Random bytes and normal English grow, and the result dialog says so. The 12-byte header is part of the output size.
- The output name field holds 46 characters. Very long paths do not fit.
- EMU8086 usually has no mouse driver. The program checks that interrupt `33h` has a handler before calling it, and is fully usable from the keyboard.
- Overwrite plus a later error removes the previous output file, because DOS create already truncated it.
- An empty input is legal for compress and encrypt. A file shorter than 12 bytes is not a SecureZip archive.
