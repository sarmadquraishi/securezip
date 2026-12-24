# SecureZip manual test plan

Run these in EMU8086 or DOSBox after `SECUREZIP.EXE` is built. Put every sample in the emulator's virtual `C:` (see `README.md`). After a restore, compare from a real command prompt in that folder, or from DOSBox:

```
FC /B ORIGINAL.TXT RESTORED.TXT
```

`FC` prints `FC: no differences encountered` when the round trip worked. A difference is a failure.

Suggested names below are what the dialog offers. On every restore, always type an output name different from the original file's name before accepting, because the suggested name equals the original and triggers the overwrite prompt. Do not use the same text as the input file either.

## 1. Text with repeated characters

Create `RUNS.TXT` with 100 bytes of `A` followed by 100 bytes of `B` (200 bytes).

Each run is stored in 3 bytes, so the payload is 6 bytes. The output size includes the 12-byte header, so `RUNS.SZP` is 18 bytes. That is smaller than 200. One extra newline at the end of `RUNS.TXT` is still smaller than the original.

1. **Compress** `RUNS.TXT` → `RUNS.SZP`.
2. Expect **Success**, action **Compressed**, output size **smaller** than the original, no "larger" warning.
3. **Decompress** `RUNS.SZP`. The suggested name is `RUNS.TXT`. Type `RUNS2.TXT` before accepting. Accepting `RUNS.TXT` is the original file and opens the overwrite prompt.
4. Expect action **Decompressed**.
5. `FC /B RUNS.TXT RUNS2.TXT` → no differences.

## 2. No repeated bytes (size grows)

Create `NORUN.TXT` with `abcdefghijklmnopqrstuvwxyz` (no 4-in-a-row run).

1. Compress to `NORUN.SZP`.
2. Expect **Success** and the line **Warning: compressed output is larger.**
3. Decompress to `NORUN2.TXT`.
4. `FC /B NORUN.TXT NORUN2.TXT` → no differences.

The operation must not fail just because the file grew.

## 3. Random binary

Create `RAND.BIN` of a few kilobytes of arbitrary bytes (a copy of any small `.EXE` or `.COM` is fine).

1. Compress to `RAND.SZP`. Expect success. A warning is normal.
2. Decompress to `RAND2.BIN`.
3. `FC /B RAND.BIN RAND2.BIN` → no differences.

This checks that the copy is binary-safe (no stop at byte `1Ah`, no CR/LF translation).

## 4. File of marker bytes `0DBh`

Create `MARK.BIN` whose bytes are all `DB` hex. Ten bytes is enough; a few hundred is better.

1. Compress to `MARK.SZP`. A single marker byte expands (it must be escaped). Longer runs shrink.
2. Decompress to `MARK2.BIN`.
3. `FC /B MARK.BIN MARK2.BIN` → no differences.

Also compress a 3-byte file whose bytes are `DB 04 41` (they look like an RLE code but are data). The restored file must still be those exact three bytes.

## 5. Empty file

Create a zero-byte file `EMPTY.DAT` (DOS: `COPY /Y NUL EMPTY.DAT`, or save an empty file into the virtual drive).

1. Compress `EMPTY.DAT`.
2. Expect **Success**, original size **0**, output size **12**, percent **n/a**. A "larger" warning is correct (the header is 12 bytes).
3. Decompress that 12-byte file to `EMPTY2.DAT`.
4. Expect original size 0, output size 0, action **Decompressed**.
5. `EMPTY2.DAT` is zero bytes. `FC /B EMPTY.DAT EMPTY2.DAT` → no differences.

A zero-byte file fed to **Decompress** directly (not a SecureZip header) must show **File is too small to be a SecureZip file** and must not create an output file.

## 6. Exactly 1024 bytes, then 1025 bytes

The read size is 1024, so these hit the block boundary.

1. Build `A1024.BIN`: 1024 bytes of `A` (`41` hex).
2. Compress, then decompress to a new name.
3. `FC /B` → no differences. The compressed file should be much smaller than 1024 (runs of 255, plus a final run of 4).
4. Repeat with `A1025.BIN`: 1025 bytes of `A`.
5. `FC /B` → no differences. The extra byte must not be lost or doubled. It extends the last run across the first and second read.

## 7. One long run across many blocks

Build `LONG.BIN`: at least 10,000 bytes of the same value (for example `A`). That is several 1024-byte reads and several 255-count RLE codes.

1. Compress, then decompress to `LONG2.BIN`.
2. Expect a large saving (on the order of 120 payload bytes plus the 12-byte header, not an exact number you must match).
3. `FC /B LONG.BIN LONG2.BIN` → no differences.
4. The progress bar must move and finish at 100%. It must not freeze or wrap the percent.

## 8. Encrypt and decrypt, right and wrong password

1. **Encrypt** `RUNS.TXT` with password `Secret` (typed twice). Output `RUNS.ENC`.
2. Expect action **Encrypted**. The size is original + 12. No compression warning (encryption does not set the RLE flag).
3. **Decrypt** `RUNS.ENC`. Type `secret` (wrong case). Expect **Wrong password.** The output file must not appear.
4. Try `Wrong1`, then `Wrong2`, then `Wrong3`. On the third failure expect **Wrong password. Decrypt cancelled.** Still no output file. `RUNS.TXT` is unchanged.
5. Decrypt again with `Secret`. Save as `RUNS3.TXT`.
6. Expect action **Decrypted**.
7. `FC /B RUNS.TXT RUNS3.TXT` → no differences.
8. Open `RUNS.ENC` in a hex viewer: the first two bytes are `S` `Z`, and the bytes after the 12-byte header are not the plaintext.

Pressing **Esc** on the password dialog must cancel without writing a file.

## 9. Compress + encrypt, then restore

1. **Compress+Encrypt** `LONG.BIN` (or `RUNS.TXT`) with password `Secret`. Suggested name ends in `.SZP`.
2. Expect action **Compressed and encrypted**.
3. **Decompress** (or **Decrypt** — both must behave the same) that `.SZP`.
4. Enter `Secret`. Suggested output uses the stored extension (`BIN` or `TXT`). Change the name so it is not the original.
5. Expect action **Decrypted and decompressed**.
6. `FC /B` against the original → no differences.
7. Decrypt the same archive with the wrong password three times. No output file. The archive and the original are unchanged.

## 10. Other error checks

Do these once; each one must return to the main window with the input file untouched.

| Action | Expected |
|--------|----------|
| Compress, input `NOFILE.TXT` | Input file not found. |
| Compress `RUNS.TXT` to output `RUNS.TXT` | Input and output names are the same. No write. |
| Compress onto a name that already exists, answer **No** | No change to that file. |
| Answer **Yes** | New archive replaces it. |
| Decompress `NORUN.TXT` (not an archive) | Not a SecureZip file. |
| Decompress a `.SZP` whose last byte was deleted in a hex editor | File is damaged. The partial output is deleted. |
| Start compress and press **Esc** in the file dialog | Back at the main menu. Nothing created. |
| Choose **6 Exit** or press **Esc** on the main window | Back at the DOS prompt, cursor visible, 80x25 text mode. |

## 11. Keyboard, and mouse if you have one

1. With no mouse driver, arrows, Tab, Shift+Tab, Enter, Esc, and keys 1–6 all work. Status shows **Ready (keyboard only)**.
2. If `INT 33h` is present, clicking a button runs it, and clicking **OK** / **Cancel** / a text field in a dialog does the same thing as the keyboard.
3. While a field is focused, the caret is the inverted cell. Backspace, Left, Right, and Delete edit only that field.

## What "pass" means

A round trip passes only when `FC /B` reports no differences **and** the result dialog's action matches the flags you set (compressed, encrypted, or both). A damaged, truncated, or wrong-password case passes when the program shows the message in the table above and does not leave a new output file behind.
