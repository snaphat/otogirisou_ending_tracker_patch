; Otogirisou ending checklist for ButThouMust English v1.2, with Honorifics On or Off. The input is a headerless English
; v1.2 ROM.
;
; The patch adds Endings to the populated bookmark menu and reads the selected bookmark's existing ending flags. The
; checklist reuses the game's paper graphics and temporarily replaces bookmark tiles in the font buffer. Opening saves
; the bookmark tiles before replacing them with prepared checklist tiles. Closing copies the saved tiles back. Both
; operations copy the changed font buffer tiles to VRAM using direct memory access (DMA).
;
; Addresses are hexadecimal SNES CPU addresses. VRAM addresses include their byte or word units.
asar 1.90
lorom

assert read3($02BB14) == $BB9D20
assert read3($02BEAC) == $BEF120
assert read4($00A57F) == $AD30E208

; ROM placement
; The patch allocates routines and tables in these FF-filled ranges of the English v1.2 ROM:
; - 00:FC00..FC15 and 00:FCB8..FCCB.
; - 02:AF40..AFE9, 02:B2CE..B333, and 02:D8BD..D9FF.
; Bank-20 routines and data use the zero-filled ranges checked by AssertRomFill below.
;
; AssertRomFill
;
; Purpose:
;   Checks the input ROM bytes before assembly writes to allocated space.
;
; Args:
;   start: Inclusive CPU address of the checked ROM range.
;   end: Exclusive CPU address in the same mapped ROM bank.
;   value: Required byte value, $00..$FF.
;
; Result:
;   A mismatching byte fails assembly.
macro AssertRomFill(start, end, value)
    for location = <start>..<end>
        assert read1(!location) == <value>
    endfor
endmacro

%AssertRomFill($00FC00, $00FC07, $FF)
%AssertRomFill($00FCB8, $00FCCC, $FF)
%AssertRomFill($02AF40, $02AFE9+1, $FF)
%AssertRomFill($02B2CE, $02B333+1, $FF)
%AssertRomFill($02D8BD, $02D9FF+1, $FF)
%AssertRomFill($20B000, $20B05D, $00)
%AssertRomFill($20B200, $20B23D, $00)
%AssertRomFill($20B400, $20B500, $00)
%AssertRomFill($20B600, $20B610, $00)
%AssertRomFill($20B780, $20B784, $00)
%AssertRomFill($20B800, $20B8DC, $00)
%AssertRomFill($20FD00, $20FD15, $00)
%AssertRomFill($20FE00, $20FE21, $00)
%AssertRomFill($20FED8, $20FF09, $00)
%AssertRomFill($20FF10, $20FF29, $00)
%AssertRomFill($20FF30, $20FF34, $00)
%AssertRomFill($16AE00, $16B000, $00)

; Working memory
; ==============
;
; Game's font buffer
; ------------------
; The font buffer begins at 7F:0000. Its tile graphics begin at 7F:0010; VRAM copies use that address as the start of
; tile zero. Each 8x8 tile is 16 bytes with two bits per pixel (2bpp), stored in alternating bitplane bytes. A pixel's
; two bits select its palette color; zero is transparent. Successive full tile rows in this buffer are 512 bytes apart.
;
; Checklist rectangle
; -------------------
; The checklist replaces eleven adjacent tiles in each of eighteen rows. Each copied portion of a row is 176 bytes, for
; 198 tiles and 3,168 bytes. Copies to the two buffers below store these portions consecutively, without the 336-byte
; gaps between rows in the game's font buffer.
;
; WRAM allocations
; ----------------
; Address range       Size (bytes)  Purpose
; 7F:4800..545F        3168          Cached checklist tiles
; 7F:5800..645F        3168          Backup of replaced bookmark tiles
;
; WRAM use and lifetime
; ---------------------
; The native title-fade and bookmark-menu paths leave both ranges unused.
;
; The cache is retained from title preparation through bookmark selection. The backup is retained from CopyCachedLabels
; through restoration. Their contents are no longer needed after leaving bookmark selection to start a game or enter
; name entry. A subsequent title fade rebuilds the cache. The preparation counter uses 7F:5800..5801 before a bookmark
; backup exists.
;
; Rendering sequence
; ------------------
; Title preparation draws the heading and ending names in the game's font buffer without shadows, then caches the
; rendered label tiles. Opening copies bookmark tiles to the backup buffer, copies checklist tiles into the same font
; buffer rectangle and draws cross-out lines according to the selected bookmark's flags. The cached tiles remain
; unmarked. Closing copies the backup into the font buffer. The opening and closing paths copy the affected font buffer
; rows to VRAM.
;
; Paper graphics and tilemap
; --------------------------
; DrawChecklist builds the paper tilemap at 7E:C800..CFFF from the native template at 7E:C000. Its entries select the
; game's paper fill, border, and fold graphics, with their palette, flips, and screen positions.
;
; Text priority
; -------------
; The game's font tilemap attribute bytes begin at 7F:8010. Bit 5 in each byte corresponds to the tilemap's priority
; bit. SetTextPriority changes that bit for the checklist rectangle while retaining the other attributes. The font
; priority is lowered before the VRAM graphics update and raised afterward, keeping text behind the paper during the
; transition.
;
; Register conventions
; ====================
; Unless an entry states otherwise, A/X/Y are 16 bits, decimal arithmetic is disabled, and direct page D=0. Direct-page
; offsets therefore address low WRAM. DB is the data-bank register used by absolute memory operands. Menu hooks enter
; with DB=02 and title preparation uses DB=00; both mirror low WRAM. MVN sets DB to its destination bank. The font
; buffer copy routines leave DB=7F. The menu restores DB=02 before table reads. UploadChecklistRows requires DB=00 or 02
; so its absolute hardware-register accesses reach the SNES registers. Native font initialization supplies the layout,
; line height at $18D7, and spacing at $18DB. Preparation sets its own cursor and glyph height. Processor flags are not
; preserved unless explicitly listed.

; The title's JSR $DDB8 calls PrepareTitleCache at $FCB8. The shared fade routine also serves other screens, so
; preparation runs at this call site. Incoming A=0 resets the preparation counter.
org $00D47B
    jsr.w PrepareTitleCache

; The slot-menu hook routes Endings through HandleBookmarkChoice and leaves the native result values for Start, Delete,
; and Cancel unchanged.
org $02BB14
    jsr.w HandleBookmarkChoice

; DrawSlotMenu calls the native prompt builder at $BEF1, then extends its tilemap with the Endings row.
org $02BEAC
    jsr.w DrawSlotMenu

; The four menu rows return Start=0, Endings=$80, Delete=1, Cancel=2. Endings uses a negative eight-bit value so the
; added handler can recognize it while preserving the original result values for the other actions.
org $02BC48
    db $00,$80,$01,$02

; DecodeGlyphRows
;
; Purpose:
;   Decodes a checklist glyph with the native bit reader, then draws it with the native glyph writer. The return address
;   at ChecklistGlyphReturn identifies this call to DrawOptionalShadow, which skips its shadows.
;
; Inputs:
;   DB=00, D=0; A/X/Y=16 bits.
;   $14..$16 = ROM glyph pointer; $17 = starting bit offset.
;   $1A83 = glyph width, 1..7 pixels; $1A85 = height, 9 rows. $1A7F/$1A81 = cursor; $18D7 = native line height.
;
; Memory:
;   Native $00A57F decodes nine 16-bit rows at $1A5D..$1A6E and advances $17. Native $00A611 draws those rows into the
;   font buffer without shadows on this call. It does not advance the horizontal cursor.
;
; Returns:
;   RTL returns to ReadGlyph with DB=00 and caller register widths. ReadGlyph then enters the native cursor-advance
;   routine at $02B6BE.
;
; Clobbers:
;   A, X, Y, $10..$19, glyph rows, native font scratch, and font tiles. The bit reader uses eight-bit indices, clearing
;   their high bytes.
org $00FC00
DecodeGlyphRows:
    jsr.w $A57F
    jsr.w $A611
ChecklistGlyphReturn:
    rtl
assert pc() == $00FC07

; PrepareTitleCache
;
; Purpose:
;   Runs checklist preparation during the title's native palette fade.
;
; Inputs:
;   At $00D47B: A=0, X=$0300, Y=$0080, DB=00, D=0; 16-bit registers. X/Y supply the existing fade parameters to native
;   $00DDCE.
;
; Memory:
;   Initializes the preparation counter at 7F:5800 to zero. Preparation changes the font buffer, cached checklist tiles,
;   and native font scratch.
;
; Returns:
;   Returns when the native fade counter $18AC becomes zero; A=0, DB=00.
;
; Clobbers:
;   A, X, Y, preparation buffers, and the scratch used by PrepareCacheStep.
;
; Timing requirement:
;   $008C47 waits for a frame before each preparation step. The loop tests only the fade counter; it does not wait for
;   preparation state $15. Preparation must finish before the native fade ends for the cache to be valid. Changes to the
;   fade, labels, or per-step work affect this budget.
org $00FCB8
PrepareTitleCache:
    sta.l $7F5800
    jsr.w $DDCE
WaitForTitleFade:
    jsr.w $8C47
    jsl.l PrepareCacheStep
    lda.w $18AC
    bne WaitForTitleFade
    rts
assert pc() == $00FCCC

; CopySixBytes / CopyTilemapBytes
;
; Purpose:
;   Copies menu tilemap entries within bank 7E.
;
; Inputs:
;   X = source byte offset; Y = destination byte offset; 16-bit registers. CopySixBytes copies six bytes (three tilemap
;   entries). CopyTilemapBytes instead accepts byte-count-minus-one in A; the paper loop uses A=9 to copy ten bytes
;   (five entries).
;
; Returns:
;   DB=7E; X/Y advance by the copied byte count; A=advanced Y. Carry is preserved for DimSlotMenu's subsequent SBC/ADC
;   calculations.
;
; Clobbers:
;   A, X, Y, DB, and the destination tilemap bytes.
org $02AF9C
CopySixBytes:
    lda.w #$0005                ; MVN count is six bytes minus one.
CopyTilemapBytes:
    mvn $7E,$7E
    tya
    rts
assert pc() == $02AFA4

; DrawSlotMenu
;
; Purpose:
;   Adds the Endings row to a populated bookmark's existing slot menu.
;
; Inputs:
;   DB=02; 16-bit registers. X is relative to 7E:C800; Y identifies the native template. C=1 for a validated populated
;   slot, C=0 for an empty one.
;
; Memory:
;   Native $02BEF1 copies the template and restores the incoming carry. A populated slot moves five tilemap rows down
;   two rows, then writes the added option and lower border. MVP copies backward to retain source bytes where the source
;   and destination overlap. Empty slots are not extended.
;
; Returns:
;   Empty slot: DB=02, C=0. Extended slot: DB=7E, C=1. Both paths retain 16-bit A/X/Y.
;
; Clobbers:
;   A, X, Y, DB, and the populated slot's menu tilemap entries.
org $02AF40
DrawSlotMenu:
    jsr.w $BEF1
    bcc ReturnFromSlotMenu
    txa
    adc.w #$C7FE                ; C=1 converts advanced X to its last byte.
    tax
    adc.w #$0080                ; Two tilemap rows down (64 bytes per row).
    tay
    lda.w #$013F                ; Five 64-byte rows, minus one for MVP.
    mvp $7E,$7E
    txa
    adc.w #$0023
    tax
    lda.w #$38AE
CopyAddedMenuTiles:
    sta.w $0006,x
    inx
    inx
    inc
    cmp.w #$38B2
    bne CopyAddedMenuTiles
WriteMenuBottomTiles:
    sta.w $0042,x
    inc
    sta.w $0044,x
ReturnFromSlotMenu:
    rts
assert pc() == $02AF6F

; DimSlotMenu
;
; Purpose:
;   Places the game's dimmed slot menu behind the ending checklist.
;
; Inputs:
;   DB=02, D=0; 16-bit registers; $20 = selected zero-based bookmark slot.
;
; Memory:
;   Native $02BED4 constructs the nested prompt and its slot-relative offset. $12 counts rows; X/Y address bank-7E
;   tilemap bytes. The final branch uses WriteMenuBottomTiles and its RTS to return to DimSlotMenu's caller.
;
; Returns:
;   DB=7E, C=0; 16-bit A/X/Y.
;
; Clobbers:
;   A, X, Y, $12, DB, and the dimmed menu's tilemap entries.
;
; Carry dependency:
;   CopySixBytes preserves C=0. SBC #$00C5 therefore subtracts $00C6; its C=1 makes the following ADC #$007F add $0080.
org $02AF6F
DimSlotMenu:
    jsr.w $BED4
    stx.w $0012
    asl
    adc.w #$C7C0
    tax
    adc.w #$0080
    tay
CopyDimmedMenuRow:
    jsr.w CopySixBytes
    sbc.w #$00C5
    tax
    adc.w #$007F
    tay
    dec.b $12
    bpl CopyDimmedMenuRow
    lda.w #$38B4
    bra WriteMenuBottomTiles
assert pc() == $02AF92

; ReturnNativeChoice
;
; Purpose:
;   Returns an ordinary slot-menu choice to the native bookmark handler.
;
; Inputs:
;   Eight-bit A contains the native choice. The branch from HandleBookmarkChoice retains the original hook's return
;   address.
;
; Returns:
;   A is unchanged. RTS returns through that hook's existing stack frame.
;
; Clobbers:
;   None at this entry.
org $02B2CE
ReturnNativeChoice:
    rts
assert pc() == $02B2CF

; HandleBookmarkChoice
;
; Purpose:
;   Handles Endings and returns every other native slot-menu result intact.
;
; Inputs:
;   Eight-bit A, DB=02, D=0; $20 = selected zero-based bookmark slot. Native $02BB9D restores the caller's accumulator
;   width on return.
;
; Memory:
;   Saves the color word at $0C9F on the stack. DrawChecklist changes the paper tilemap, font buffer rectangle,
;   checklist backup, palette color, and font priority. Native $02A900 validates the slot and may initialize a slot
;   whose checksum is invalid. Its multiplier leaves the one-based slot number times $05E3 at $4A for ending-flag reads.
;
; Returns:
;   Ordinary choice: native result in eight-bit A. Endings: waits for B, restores bookmark tiles and color, then
;   restores caller status. A's low byte is $50, selecting the native menu-close path through the caller's DEC/BNE at
;   $02BB17.
;
; Clobbers:
;   A, X, Y and the menu, font, copy, and validation routines' scratch.
;
; Stack and bank dependencies:
;   REP #$30 establishes 16-bit registers before drawing or restoring tiles. PER supplies WaitForChecklistBack-1 and PHP
;   supplies the status expected by $02BF46's PLP/RTS tail. B is bit 6 of input byte $CB. On closing, PHB/PLB restores
;   DB after RestoreBookmarkText leaves DB=7F. UploadChecklistRows requires DB=00 or 02 for its hardware-register
;   writes.
org $02B2CF
HandleBookmarkChoice:
    jsr.w $BB9D
    ora.b #$00
    bpl ReturnNativeChoice
    php
    rep.b #$30
    jsr.w DimSlotMenu
    jsl.l $00933B
    lda.b $20
    inc
    jsl.l $02A900
    ldx.w $0C9F
    phx
    jsr.w NormalizeChecklistSlot
    per WaitForChecklistBack-1
    php
    jmp.w $BF46
WaitForChecklistBack:
    jsl.l $0092DF
    jsl.l $0092EF
    bit.b $CB
    bvc WaitForChecklistBack
    pla
    jsr.w RestoreFontColor
    ldy.w #$5800
    phb
    jsl.l RestoreBookmarkText
    plb
    jsl.l UploadChecklistRows
    plp
    rts
assert pc() == $02B314

; DrawThreeSymbols
;
; Purpose:
;   Processes up to three checklist stream symbols per title-fade iteration.
;
; Inputs:
;   DB=00, D=0; 16-bit registers. ClearPreparationRows initializes the stream, cursor, and nine-row glyph height. The
;   game supplies the native font layout, line height, and spacing before preparation starts.
;
; Returns:
;   RTL returns to the title fade. An end marker enters FinishTextStep, which skips the remaining symbol calls and
;   returns through the same RTL.
;
; Clobbers:
;   A, X, Y, stream state, and native font scratch. Glyphs modify the font buffer; row controls change the text cursor.
org $02AF92
DrawThreeSymbols:
    jsr.w DecodeLabelSymbol
    jsr.w DecodeLabelSymbol
    jsr.w DecodeLabelSymbol
    rtl
assert pc() == $02AF9C

; DrawChecklist
;
; Purpose:
;   Builds the paper tilemap and replaces bookmark tiles with the checklist.
;
; Inputs:
;   D=0; 16-bit registers; A = one-based slot number with color removed. Incoming DB is unused. Copy helpers set DB, and
;   PHK/PLB selects DB=02 before table reads. C=1 from validation; $4A = one-based slot number times $05E3.
;
; Memory:
;   Paper entries are copied from the template at 7E:C000 into 7E:C800..CFFF to select the existing paper edges, fill,
;   and fold. CopyCachedLabels saves bookmark tiles and replaces them with shadow-free checklist tiles. Endings marked
;   as reached receive cross-out lines.
;
; Returns:
;   DB=02; returns through the SetTextPriority entry following this routine. $14 ends at $22 for the upper rectangle or
;   $32 for the lower rectangle.
;
; Clobbers:
;   A, X, Y, $10..$15, the font buffer rectangle, bookmark backup, palette color at $0C9F, font priority, and the
;   transfer routines' hardware state.
;
; Position and flag dependencies:
;   Slot 1 uses the upper rectangle; slots 2 and 3 share the lower rectangle. $14 begins at $04 or $14 and increases by
;   three for each twelve-pixel row. $10 is the final paper-body row offset used to place the fold. EndingFlags is read
;   at byte offsets 18,16,...,0. Native $02A630 receives the flag byte offset in A and slot multiplier in X; only result
;   1 draws a line. It preserves carry, and DrawCompletionStroke returns C=0, so ADC #3 advances exactly three selector
;   units.
;
; Display ordering:
;   ClearTextPriority lowers text priority before the font tiles are copied to VRAM. Execution then continues into
;   SetTextPriority with A=$2020, raising priority so the finished lettering appears over the paper.
org $02D8BD
DrawChecklist:
    dec
    beq SelectChecklistPosition
    lda.w #$0200
SelectChecklistPosition:
    tay
    xba
    rol                         ; Validation C=1 yields 1 (upper) or 5 (lower).
    asl
    asl
    sta.b $14                   ; 4 or $14; bit 4 selects the font rectangle.
    tya
    adc.w #$CCB8
    sta.b $10
    sbc.w #$040F                ; Clear carry makes SBC subtract one more than its operand.
    tay
    ldx.w #$C026
CopyPaperRow:
    lda.w #$0009                ; Left edge plus four fill tiles.
    jsr.w CopyTilemapBytes
    phx
    tyx
    dex
    dex                         ; Overlap repeats the preceding fill word.
    jsr.w CopySixBytes
    plx
    cpy.b $10
    php
    bne CopyPaperRightEdge
    ldx.w #$C170                ; Native first fold row.
CopyPaperRightEdge:
    jsr.w CopySixBytes
    clc
    adc.w #$002A
    tay
    ldx.w #$C1A6                ; Native bottom fold row.
    plp
    beq CopyPaperRow
    ldx.w #$C0A6                ; Native blank paper row.
    bcc CopyPaperRow
    jsl.l CopyCachedLabels
    phk
    plb
    lda.w #$31AD                ; Palette color for cross-out lines.
    jsr.w SetFontColor
    ldy.w #$0012
ReadEndingFlag:
    lda.w EndingFlags,y
    ldx.b $4A
    jsr.w $A630
    dec
    bne AdvanceEndingRow
    phy
    jsr.w DrawCompletionStroke
    ply
AdvanceEndingRow:
    lda.b $14
    adc.w #$0003
    sta.b $14
    dey
    dey
    bpl ReadEndingFlag
    jsr.w ClearTextPriority
    jsl.l UploadChecklistRows
    lda.w #$2020                ; Sets priority in both attribute bytes of each word.
assert pc() == $02D934

; SetTextPriority
;
; Purpose:
;   Changes text priority for the eleven-column, eighteen-row rectangle.
;
; Inputs:
;   DB=02, D=0; 16-bit registers; $20 = zero-based bookmark slot, 0..2. A=$2020 sets bit 5 in each attribute byte; A=0
;   clears those bits.
;
; Memory:
;   PriorityOffsets supplies X for accesses at 7F:000E,X. The loop changes font tilemap attribute bytes and $12 while
;   retaining nonpriority bits. Native $02BF6E uses the same bit to dim text in existing prompts.
;
; Returns:
;   DB=02, C=0; native $009387 requests the attribute-byte copy to VRAM.
;
; Clobbers:
;   A, X, Y, $12, and the rectangle's font tilemap attribute bytes.
;
; Carry dependency:
;   ASL starts the address calculations with C=0. The subsequent additions do not overflow, and the native request
;   routine preserves carry.
org $02D934
SetTextPriority:
    sta.b $12
    lda.w $0020
    and.w #$0003
    asl
    tax
    lda.w PriorityOffsets,x
    tax
    ldy.w #$0012
UpdateTextPriority:
    lda.l $7F000E,x
    and.w #$DFDF
    ora.b $12
    sta.l $7F000E,x
    inx
    txa
    bit.w #$000F
    bne UpdateTextPriority
    adc.w #$0016                ; Ten byte steps plus $16 = next 32-byte row.
    tax
    dey
    bne UpdateTextPriority
    jsl.l $009387
    rts
; NormalizeChecklistSlot
;
; Purpose:
;   Removes the color byte from a validated slot result before DrawChecklist.
;
; Inputs:
;   A's low byte = one-based slot; high byte = bookmark color; C=1; D=0; 16-bit registers; incoming DB is unused.
;
; Returns:
;   Jumps to DrawChecklist, which returns through SetTextPriority's RTS.
;
; Clobbers:
;   Those of DrawChecklist; AND does not change carry.
NormalizeChecklistSlot:
    and.w #$00FF
    jmp.w DrawChecklist
assert pc() == $02D96B

; ReadGlyphEntry
;
; Purpose:
;   Jumps to ReadGlyph from DecodeLabelSymbol's short backward branch.
;
; Inputs:
;   A = decoded glyph leaf index; DB=00, D=0; 16-bit registers. ReadGlyph also requires the initialized cursor, height,
;   and spacing.
;
; Returns:
;   ReadGlyph returns through the native cursor-advance routine to the active JSR in DrawThreeSymbols.
;
; Clobbers:
;   Those of ReadGlyph; none added by this entry.
org $02B314
ReadGlyphEntry:
    jmp.w ReadGlyph
assert pc() == $02B317

; FinishTextStep
;
; Purpose:
;   Completes stream decoding and advances preparation to the tile-copy state.
;
; Inputs:
;   16-bit A. The stack contains DecodeLabelSymbol's two-byte JSR return above the title fade's three-byte JSL return
;   address.
;
; Returns:
;   PLA discards the JSR return. The jump to AdvancePreparationState increments the counter, sets DB=00, and uses RTL to
;   return directly to the title fade. Remaining symbol calls in DrawThreeSymbols are skipped.
;
; Clobbers:
;   A, DB, stack entries described above, and the preparation counter.
org $02B317
FinishTextStep:
    pla
    jml.l AdvancePreparationState
assert pc() == $02B31C

; RestoreFontColor / ClearTextPriority
;
; Purpose:
;   Lowers font priority and synchronizes with the game's queued VRAM work before its graphics are replaced in VRAM.
;   RestoreFontColor first writes the saved palette color; ClearTextPriority skips the color write.
;
; Inputs:
;   DB=02, D=0; 16-bit registers. RestoreFontColor: A = saved color word from HandleBookmarkChoice's stack.
;   ClearTextPriority: A is unused.
;
; Memory:
;   SetFontColor changes $0C9F and requests the palette copy. SetTextPriority clears the rectangle's priority bits,
;   using TDC to supply zero because D=0.
;
; Returns:
;   The jump to native $02B653 requests queued VRAM work and waits a frame. The caller then restores or transfers the
;   font tiles. DB remains 02.
;
; Clobbers:
;   A, X, Y, $12, font tilemap attributes, and the native request flags.
org $02AFBE
RestoreFontColor:
    jsr.w SetFontColor
ClearTextPriority:
    tdc
    jsr.w SetTextPriority
    jmp.w $B653
assert pc() == $02AFC8

; DecodeLabelSymbol
;
; Purpose:
;   Decodes one checklist glyph or cursor control with native Huffman reader $02C145. Glyph leaves index GlyphPointers;
;   controls change rows or end preparation.
;
; Inputs:
;   DB=00, D=0; 16-bit registers.
;   $52..$54 = stream ROM pointer; $55 = stream bit position.
;   $1A7F/$1A81 = horizontal/vertical pixel cursor.
;
; Returns:
;   Values below $57 enter ReadGlyphEntry. For higher values, odd means end and enters FinishTextStep; even adds (value
;   >> 1) & $0F to the vertical cursor and resets the horizontal cursor to zero.
;
; Clobbers:
;   A, X, Y, stream/font scratch, cursor, and any font tiles written by a glyph.
;
; Stream controls:
;   $BE supplies the heading's 15-pixel row advance; $58 supplies a 12-pixel ending-row advance; $6B terminates the
;   stream. LSR leaves C=0 for even controls, and the supplied coordinates do not overflow during ADC.
org $02B31C
DecodeLabelSymbol:
    jsr.w $C145
    cmp.w #$0057
    bcc ReadGlyphEntry
    lsr                         ; Odd control=end; even control=row advance.
    bcs FinishTextStep
    and.w #$000F
    adc.w $1A81                 ; Even row control leaves C=0 after LSR.
    sta.w $1A81
    stz.w $1A7F
    rts
assert pc() == $02B334

; ReadGlyph
;
; Purpose:
;   Draws a decoded checklist glyph and advances the text cursor.
;
; Inputs:
;   A = glyph leaf index below $57; DB=00, D=0; 16-bit registers. $1A85 = height, 9 rows; $1A7F/$1A81 = pixel cursor;
;   $18DB = native spacing.
;
; Memory:
;   GlyphPointers supplies a two-byte GlyphPixels address in bank 20. Its low three bits encode width. $14..$16 receives
;   the ROM pointer; $17 starts at the width to skip that many leading padding bits. $1A83 receives the width;
;   DecodeGlyphRows fills the glyph-row buffer.
;
; Returns:
;   A nonzero width calls DecodeGlyphRows to decode and draw the glyph. Both paths then jump to native $02B6BE to
;   advance the cursor. A zero width advances by native spacing without drawing; leaf $01 is a space.
;
; Clobbers:
;   A, X, Y, $10..$19, native font scratch, cursor/dimensions, and font tiles.
;
; Spacing variant:
;   Leaf $0F is the e after t in Monster. It has the same four-pixel width and pixels as ordinary e ($50), but moves the
;   cursor one pixel left before drawing. The label stream uses this leaf for each t-e pair.
;
; Shadow generation:
;   The native writer normally calls $00FFA0 from $00A6E3 to generate shadow bits in the odd bitplane bytes.
;   DrawOptionalShadow skips that call for the writer entry inside DecodeGlyphRows. Checklist glyphs therefore write
;   only letter pixels in the even bitplane bytes.
org $02D96B
ReadGlyph:
    tax
    cpx.w #$000F
    bne LoadGlyphPixels
    dec.w $1A7F
LoadGlyphPixels:
    txa
    asl
    tax
    lda.l GlyphPointers,x
    sta.b $14
    and.w #$0007
    sta.w $1A83
    beq AdvanceBlankGlyph
    ldy.w #$0020
    sty.b $16
    sta.b $17
    jsl.l DecodeGlyphRows
    jmp.w $B6BE
AdvanceBlankGlyph:
    jmp.w $B6BE
assert pc() == $02D996

; DrawCompletionStroke
;
; Purpose:
;   Draws one ending's cross-out line into the game's font buffer.
;
; Inputs:
;   DB=02, D=0; 16-bit registers; Y = even table byte offset, 0..18. $14 = row selector maintained by DrawChecklist.
;   PartialTileMasks and FullTileCounts describe the line's width.
;
; Memory:
;   Modifies words at 7F:0000,X. X is a word-aligned byte offset. StoreLinePixels uses $10 for its pixel mask.
;
; Returns:
;   C=0, allowing DrawChecklist's next ADC #3 to advance exactly three units.
;
; Clobbers:
;   A, X, Y, $10, and the line's font buffer pixels.
;
; Address calculation:
;   LSR's carry participates in ADC #$03B3 and selects alternating pixel-row alignment for twelve-pixel line spacing.
;   ORA/ASL produces the even byte offset. The final ASL leaves C=0 for additions of $10 between tiles. The partial mask
;   is saved while the full-tile count is used as a loop counter, then drawn by falling through into StoreLinePixels.
org $02D99A
DrawCompletionStroke:
    lda.l $000014
    lsr
    xba
    adc.w #$03B3
    ora.w #$0003
    asl
    tax
    lda.w PartialTileMasks,y
    pha
    lda.w FullTileCounts,y
    tay
DrawFullLineSection:
    lda.w #$00FF
    jsr.w StoreLinePixels
    txa
    adc.w #$0010
    tax
    dey
    bne DrawFullLineSection
    pla
; StoreLinePixels
;
; Purpose:
;   Adds the current cross-out mask to one font buffer word.
;
; Inputs:
;   A = pixel mask in the low byte, with a zero high byte. X = even byte offset from 7F:0000; DB=02, D=0; 16-bit
;   registers. Y and carry belong to the surrounding line loop.
;
; Memory:
;   Stores the mask in $10, XORs the font word with it, swaps bytes, ORs in the mask, and writes the word back at
;   7F:0000,X.
;
; Returns:
;   X, Y, DB, and carry are preserved.
;
; Clobbers:
;   A, $10, and the addressed font buffer word.
;
; Pixel result:
;   If b0/b1 are the original bitplane bits and m is the line-mask bit, the result is b0' = b1 OR m, b1' = b0 XOR m. A
;   set mask bit produces color index 1 on a letter pixel and index 3 on a background pixel. An unset mask bit swaps the
;   planes. Pixels beyond the final partial mask are zero because the line width covers the lettering and shadow drawing
;   is disabled for checklist glyphs.
StoreLinePixels:
    sta.w $0010
    eor.l $7F0000,x
    xba
    ora.b $10
    sta.l $7F0000,x
    rts
assert pc() == $02D9CE

; LimitMenuCursor
;
; Purpose:
;   Supplies the native Down handler with the last selectable row index.
;
; Inputs:
;   A=4 from the native AND #$0004; $24 = prompt kind; DB=02; 16-bit registers.
;
; Returns:
;   X=3 for kind 0 (the populated four-row slot menu). Other kinds return X=1 for the native two-choice prompts,
;   including empty slots. The following native CPX $26 uses this result.
;
; Clobbers:
;   A and X.
org $02BC07
LimitMenuCursor:
    ldx.w $0024
    beq SetMenuCursorLimit
    lsr
SetMenuCursorLimit:
    tax
    dex
assert pc() == $02BC0F

; SetFontColor
;
; Purpose:
;   Changes one font palette color and requests a copy to color memory.
;
; Inputs:
;   A = SNES color word; DB=02, D=0; 16-bit registers. DrawChecklist uses $31AD; closing supplies the saved original
;   word.
;
; Memory:
;   Writes the WRAM palette word at $0C9F, entry 3, for cross-out pixels. Native $02B744 calls $009383 to request a copy
;   to SNES color memory (CGRAM), then returns to this routine's caller.
;
; Returns:
;   A/X/Y, DB, register widths, and carry are preserved. N/Z reflect A because the native routine restores status before
;   its final PLA.
;
; Clobbers:
;   $0C9F and the native palette-copy request flag.
org $02AFB8
SetFontColor:
    sta.w $0C9F
    jmp.w $B744
assert pc() == $02AFBE

; UploadChecklistRows
;
; Purpose:
;   Copies the checklist rectangle's eighteen font buffer rows to VRAM. Opening supplies checklist tiles; closing
;   supplies restored bookmark tiles.
;
; Inputs:
;   DB=00 or 02, D=0; 16-bit registers. $14 = an initial or final position accepted by SelectFontRectangle. VMAIN
;   ($2115)=$80; HDMAEN ($420C)=0, as set by the native menu.
;
; Memory:
;   SelectFontRectangle supplies X=$0550 or $1550 and Y=18. Channel 7 reads 176 bytes per row from bank 7F, then skips
;   336 bytes to the next row. The total copied tile graphics are 3,168 bytes.
;
; Returns:
;   DB is unchanged; A=$2950 or $3950, Y=0, C=0. The close handler relies on A's low byte being $50. X advances to the
;   next font buffer row.
;
; Clobbers:
;   A, X, Y, DMA channel 7, $2116, and the corresponding VRAM tile graphics. VMAIN is unchanged. The word write to
;   MDMAEN also writes HDMAEN=0.
;
; Timing and addressing:
;   BIT $4212 waits through visible scanlines to the next vertical blank. DMA writes through $2118/$2119 using
;   DmaSettings. The destination word address is $6000 + (X-$0010)/2: the WRAM font tiles start at $0010, corresponding
;   to VRAM word address $6000. Here $6000 is a word address, equivalent to byte address $C000.
org $20B200
UploadChecklistRows:
    jsr.w SelectFontRectangle
    lda.w #$0080                ; Vertical-blank status bit in $4212.
WaitForVisibleScanlines:
    bit.w $4212
    bne WaitForVisibleScanlines
WaitForNextVblank:
    bit.w $4212
    beq WaitForNextVblank
    dec                         ; $80 - 1 selects WRAM bank $7F for DMA.
    sta.w $4374
    lda.l DmaSettings
    sta.w $4370
UploadFontStrip:
    txa
    lsr
    adc.w #$5FF8
    sta.w $2116
    stx.w $4372
    lda.w #$00B0
    sta.w $4375
    lda.l DmaSettings+2
    sta.l $00420B               ; MDMAEN=$80; paired HDMAEN write is $00.
    txa
    adc.w #$0200
    tax
    dey
    bne UploadFontStrip
    rtl
assert pc() == $20B23D

; SelectFontRectangle / SelectFontStart
;
; Purpose:
;   Selects the upper or lower rectangle in the game's font buffer.
;
; Inputs:
;   D=0; 16-bit registers; $14 retains the position bit from DrawChecklist. Initial values are $04/$14; final values are
;   $22/$32. Bit 4 selects the lower rectangle. Incoming DB and carry are not used.
;
; Returns:
;   A=X=$0550 (upper) or $1550 (lower), as byte offsets in bank 7F. SelectFontRectangle sets Y=18. SelectFontStart
;   preserves caller-supplied Y. DB and carry are unchanged.
;
; Clobbers:
;   A and X; Y only at SelectFontRectangle.
org $20B600
SelectFontRectangle:
    ldy.w #$0012
SelectFontStart:
    lda.l $000014
    and.w #$0010
    xba
    ora.w #$0550
    tax
    rts
assert pc() == $20B610

; CopyCachedLabels / RestoreBookmarkText
;
; Purpose:
;   CopyCachedLabels saves bookmark tiles before replacing them with cached checklist tiles. RestoreBookmarkText copies
;   a saved buffer into the selected font buffer rectangle and is also used during opening.
;
; Inputs:
;   D=0; 16-bit registers; $14 = position accepted by SelectFontRectangle. CopyCachedLabels does not use incoming A/X/Y
;   or DB.
;   RestoreBookmarkText takes the source buffer's byte offset in Y:
;   $4800 for checklist tiles or $5800 for the bookmark backup.
;
; Memory:
;   7F:4800..545F = cached checklist tiles, read only during bookmark selection.
;   7F:5800..645F = bookmark backup, written by CopyCachedLabels during bookmark selection.
;   Label preparation uses 7F:5800..5801 for its counter.
;   The selected rectangle in the game's font buffer is overwritten. Each copy transfers eighteen rows of 176 bytes.
;
; Returns:
;   DB=7F, C=0; CopyFontRectangle leaves X/Y advanced past the copied rows.
;
; Clobbers:
;   A, X, Y, DB, $12, and the destination tile graphics.
;
; Copy order:
;   CopyCachedLabels first copies the font buffer rectangle to the backup. It then selects $4800 and continues through
;   RestoreBookmarkText. SelectFontStart supplies the font buffer destination in A; TYX/TAY put source and destination
;   into CopyFontRectangle's X/Y convention.
org $20FD00
CopyCachedLabels:
    jsr.w SelectFontRectangle
    ldy.w #$5800
    jsr.w CopyFontRectangle
    ldy.w #$4800
RestoreBookmarkText:
    jsr.w SelectFontStart
    tyx
    tay
    jsr.w CopyFontRectangle
    rtl
assert pc() == $20FD15

; CopyFontRectangle
;
; Purpose:
;   Copies eighteen 176-byte portions of font buffer rows to or from a consecutive WRAM buffer. Each full font buffer
;   row is 512 bytes wide.
;
; Inputs:
;   D=0; 16-bit registers. X = source byte offset; Y = destination byte offset, both in bank 7F. Incoming DB and carry
;   are not required. Exactly one operand selects the game's font buffer below $4000; the other starts at $4800 or
;   $5800. The font buffer addresses must stay below $4000 throughout the operation, whether they are source or
;   destination. When the font buffer is the source, the advanced X after every MVN must also stay below $4000 because
;   CPX tests that value.
;
; Memory:
;   Writes 3,168 destination bytes. Consecutive storage advances 176 bytes per row; the font buffer side advances
;   another 336 bytes to skip the gap. $12 counts down from 18 to zero.
;
; Returns:
;   DB=7F, C=0. X/Y advance to the next source/destination row; A holds the font buffer side's next row offset.
;
; Clobbers:
;   A, X, Y, DB, $12, and destination tile graphics.
;
; Carry dependency:
;   CPX #$4000 tests the advanced source. C=0 identifies a font buffer source in X; C=1 identifies the consecutive
;   source and font buffer destination in Y. ADC #$0150 with C=0 and ADC #$014F with C=1 both add 336 bytes.
org $20FE00
CopyFontRectangle:
    lda.w #$0012
    sta.b $12
CopyFontStrip:
    lda.w #$00AF
    mvn $7F,$7F
    cpx.w #$4000
    bcc AdvanceFontSource
    tya
    adc.w #$014F
    tay
    bra CountFontStrips
AdvanceFontSource:
    txa
    adc.w #$0150
    tax
CountFontStrips:
    dec.b $12
    bne CopyFontStrip
    rts
assert pc() == $20FE21

; ClearPreparationRows / AdvancePreparationState
;
; Purpose:
;   Clears one font buffer row per preparation step, then initializes label decoding after the nineteenth row.
;   AdvancePreparationState is shared with stream termination and the final cache copy.
;
; Inputs:
;   ClearPreparationRows: A = counter, 0..18; DB=00, D=0; 16-bit registers. ROM 16:AE00..AFFF supplies 512 zero bytes
;   verified by AssertRomFill. AdvancePreparationState: D=0, 16-bit registers, and the title fade JSL return on the
;   stack. Incoming DB can be 00 or 7F. ReturnFromPreparation: DB=00 and the same JSL return on the stack.
;
; Memory:
;   Successive calls clear 7F:0200..27FF, nineteen 512-byte rows. The cache copy reads the first eighteen of these rows.
;   Each call clears cursor X at $1A7F. The last sets cursor Y at $1A81 to 10, glyph height at $1A85 to 9, stream
;   pointer $52..$54 to 20:B000, and stream bit position $55 to zero.
;
; Returns:
;   AdvancePreparationState increments 7F:5800 and returns with DB=00. Direct entry at ReturnFromPreparation skips the
;   increment and bank changes; finished state $15 uses that shared RTL with DB already 00.
;
; Clobbers:
;   A, X, Y, DB, cleared font rows, cursor/dimensions, stream state, and the preparation counter.
;
; Bank dependency:
;   MVN leaves DB=7F and X=$B000 after reading the zero source. STX $52 uses the advanced source offset as the stream
;   address's low word. PEA $007F/PLB selects DB=7F for the counter increment; the remaining PLB selects DB=00 for
;   return. Incoming DB is not preserved.
org $20FED8
ClearPreparationRows:
    stz.w $1A7F
    inc
    xba
    asl
    tay
    ldx.w #$AE00
    lda.w #$01FF
    mvn $7F,$16
    cpy.w #$2800
    bcc AdvancePreparationState
    lda.w #$000A
    sta.l $001A81
    dec
    sta.l $001A85
    stx.b $52
    lda.w #$0020
    sta.b $54
AdvancePreparationState:
    pea $007F
    plb
    inc.w $5800
    plb
ReturnFromPreparation:
    rtl
assert pc() == $20FF09

; PrepareCacheStep
;
; Purpose:
;   Performs one unit of checklist preparation after a title-fade frame wait.
;
; Inputs:
;   DB=00, D=0; 16-bit registers; counter at 7F:5800 initialized to zero.
;
; States:
;   $00..$12: clears one font buffer row with ClearPreparationRows.
;   $13: processes up to three symbols; stays here until the end marker.
;   $14: copies eighteen rendered rows to consecutive cached storage at
;        7F:4800, then advances to $15.
;   $15: returns without further work.
;   The counter's address is reused for bookmark backup after preparation.
;
; Returns:
;   DB=00 through the called routine's RTL or ReturnFromPreparation. The title loop decides when to stop from its fade
;   counter, not this state.
;
; Clobbers:
;   A, X, Y, state-dependent font/cache buffers, cursor, stream state, preparation counter, and the called routines'
;   native scratch.
org $20FF10
PrepareCacheStep:
    lda.l $7F5800
    cmp.w #$0013
    bcc ClearPreparationRows
    beq DrawPreparationSymbols
    lsr
    bcs ReturnFromPreparation
    ldx.w #$0200
    ldy.w #$4800
    jsr.w CopyFontRectangle
    bra AdvancePreparationState
assert pc() == $20FF29

; DrawPreparationSymbols
;
; Purpose:
;   Jumps to DrawThreeSymbols for preparation state $13.
;
; Inputs:
;   DB=00, D=0; 16-bit registers. Stream state is at $52..$55; cursor coordinates are at $1A7F/$1A81; glyph height is 9.
;   The native font layout and spacing are initialized. The title fade JSL return is on the stack.
;
; Returns:
;   JML adds no return frame. DrawThreeSymbols or FinishTextStep returns directly through the title fade's existing JSL
;   return address.
;
; Clobbers:
;   A, X, Y, stream state, cursor, native font scratch, and written font tiles. An end marker also increments the
;   preparation counter.
org $20FF30
DrawPreparationSymbols:
    jml.l DrawThreeSymbols
assert pc() == $20FF34

; PartialTileMasks
;
; Format:
;   Ten little-endian 16-bit masks for the final tile of each cross-out line. Low-byte bit 7 selects its leftmost pixel.
;   StoreLinePixels converts the mask into the font buffer's two-bitplane word representation.
;
; Use:
;   FullTileCounts supplies the preceding complete tiles. Both tables use the same ending order as EndingFlags, which
;   is the reverse of the displayed order. Reading Y=18,16,...,0 visits the list from Burning Coffin to Fireflies.
org $02AFA4
PartialTileMasks:
    dw $0080                 ; Fireflies
    dw $00F8                 ; Monster Bloodlines
    dw $00F8                 ; Monster Curse
    dw $0080                 ; Shadow
    dw $00E0                 ; Fish Monster
    dw $00FC                 ; Mother & Father
    dw $00E0                 ; Twins' Curse
    dw $00C0                 ; Delusional
    dw $00E0                 ; Burning Basement
    dw $00F0                 ; Burning Coffin
assert pc() == $02AFB8

; EndingFlags
;
; Format:
;   Ten little-endian 16-bit byte offsets into the game's one-byte flag table. The offsets count bytes; each entry in
;   this lookup table occupies a two-byte word. Y addresses the words at even byte offsets 0..18.
;
; Use:
;   Entries run from Fireflies to Burning Coffin. DrawChecklist walks them backward to match the displayed order. Native
;   $02A630 reads the flag at $7003D6 + X + A, with A=table entry and X=one-based slot number * $05E3, and returns its
;   three lowest bits. The checklist draws a line for 1. Native validation at $02A900 supplies the slot multiplier at
;   $4A.
org $02D9CE
EndingFlags:
    dw $018D                 ; Fireflies
    dw $00FC                 ; Monster Bloodlines
    dw $00C4                 ; Monster Curse
    dw $0087                 ; Shadow
    dw $006C                 ; Fish Monster
    dw $0152                 ; Mother & Father
    dw $0135                 ; Twins' Curse
    dw $003F                 ; Delusional
    dw $003B                 ; Burning Basement
    dw $002C                 ; Burning Coffin
assert pc() == $02D9E2

; FullTileCounts
;
; Format:
;   Ten little-endian 16-bit counts of complete tiles in each cross-out line. Each complete tile contributes eight
;   pixels to the line width. Every stored count is nonzero, as required by DrawFullLineSection.
;
; Use:
;   Entry order matches EndingFlags. PartialTileMasks supplies the remaining pixels after the complete tiles. Together,
;   the tile count and partial mask determine each cross-out line's width.
org $02D9E2
FullTileCounts:
    dw $0004                 ; Fireflies
    dw $0009                 ; Monster Bloodlines
    dw $0007                 ; Monster Curse
    dw $0004                 ; Shadow
    dw $0006                 ; Fish Monster
    dw $0008                 ; Mother & Father
    dw $0006                 ; Twins' Curse
    dw $0005                 ; Delusional
    dw $0009                 ; Burning Basement
    dw $0007                 ; Burning Coffin
assert pc() == $02D9F6

; PriorityOffsets
;
; Format:
;   Starting X values for SetTextPriority's 7F:000E,X accesses, in top, middle, bottom bookmark order. These select the
;   font tilemap attributes for the eleven-column, eighteen-row checklist rectangle.
;
; Use:
;   The upper rectangle is used for slot 1; the lower rectangle is shared by slots 2 and 3. Masking the selected slot's
;   color byte before indexing gives yellow and Pink Bookmarks the same rectangle positions.
org $02D9F6
PriorityOffsets:
    dw $8056,$8156,$8156
assert pc() == $02D9FC

; MenuTileCount
;
; Format:
;   Low byte of the native menu resource's tile count. $35 means 53 tiles, eight more than the original $2D (45). The
;   high byte at $07E634 is zero.
;
; Use:
;   The existing loader and decompressor use this count for the extended menu graphics that include Endings.
org $07E633
MenuTileCount:
    db $35
assert pc() == $07E634

; CompressedMenuGraphics
;
; Format:
;   Menu tile graphics encoded for the game's existing graphics decompressor.
;
; Use:
;   The native menu loader decompresses this resource. The menu tilemap selects its pre-rendered Start, Endings, Delete,
;   and Cancel graphics.
org $07E7CE
CompressedMenuGraphics:
    db $85,$E4,$5E,$6E,$F6,$4F,$08,$FF,$87,$0F,$7F,$7A,$19,$7B,$7B,$0B
    db $08,$FF,$83,$FB,$FA,$E3,$02,$5A,$81,$62,$0A,$FF,$85,$AE,$95,$B5
    db $B5,$B6,$0A,$FF,$86,$33,$AF,$B7,$BB,$27,$BF,$07,$FF,$00,$FC,$0E
    db $FF,$00,$7F,$06,$FF,$92,$F0,$80,$85,$E6,$84,$84,$F4,$00,$0F,$7F
    db $7A,$19,$7B,$7B,$0B,$FF,$04,$05,$81,$1C,$02,$A5,$82,$9D,$00,$83
    db $FB,$FA,$E3,$02,$5A,$82,$62,$FF,$80
assert pc() == $07E827

; EncodedEndingLabels
;
; Format:
;   A bitstream encoded for the game's Huffman tree: glyph leaf indices, cursor-row controls, and an end marker. Glyph
;   indices select GlyphPointers entries.
;
; Use:
;   DecodeLabelSymbol interprets row controls to establish the shared left edge and line spacing. Cross-out lines are
;   drawn later from save flags, after the cached checklist tiles have been copied into the font buffer.
org $20B000
EncodedEndingLabels:
    db $5E,$00,$3F,$00,$27,$CF,$EB,$00,$83,$00,$7C,$BE,$20,$8A,$01,$D5
    db $EB,$00,$83,$00,$7C,$AF,$91,$72,$0A,$AC,$EA,$D5,$75,$00,$85,$00
    db $CD,$55,$12,$7E,$00,$F1,$CC,$EF,$00,$23,$AD,$4E,$60,$49,$6D,$98
    db $59,$B9,$B1,$A4,$56,$95,$83,$D2,$4E,$00,$62,$B2,$55,$F5,$D4,$F8
    db $C2,$AF,$4E,$00,$62,$B2,$CD,$EF,$00,$23,$AD,$4E,$00,$62,$B2,$ED
    db $39,$41,$E0,$BB,$00,$A5,$AA,$1C,$A6,$A2,$0B,$25,$14
assert pc() == $20B05D

; GlyphPointers
;
; Format:
;   Little-endian two-byte GlyphPixels addresses in bank 20, indexed by twice the decoded Huffman leaf index. An
;   address's three lowest bits encode its glyph's width in pixels. Padding in GlyphPixels places each record at an
;   address with the required low bits.
;
; Use:
;   ReadGlyph uses the complete address as its source pointer, extracts the width, and skips that many leading bits
;   before decoding the rows. Leaf $01 has a zero entry and advances a space without drawing. Other zero entries are not
;   used by EncodedEndingLabels.
org $20B400
GlyphPointers:
    dw $0000,$0000,$0000,$0000,$B804,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$0000,$B80D,$0000,$B814
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$B81D,$0000,$0000,$0000
    dw $0000,$B825,$B82C,$0000,$0000,$0000,$0000,$B834
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $B839,$0000,$B83C,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$B844,$B84C,$B853,$B85C,$B865,$B86F
    dw $B87E,$B88C,$B893,$0000,$B89D,$B8A9,$B8AC,$B8B5
    dw $B8BC,$0000,$0000,$B8C5,$B8CC,$B8D1,$B8D5,$0000
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
    dw $0000,$0000,$0000,$0000,$0000,$0000,$0000,$0000
assert pc() == $20B500

; DmaSettings
;
; Format:
;   $1801 sets DMA mode 1 and destination $2118/$2119 for VRAM writes when stored as a word at the channel's $4370/$4371
;   registers. $0080 starts channel 7 through MDMAEN ($420B); the high byte of that word write clears HDMAEN ($420C).
;
; Use:
;   UploadChecklistRows configures channel 7 and starts each font-row copy with these two words.
org $20B780
DmaSettings:
    dw $1801,$0080
assert pc() == $20B784

; GlyphPixels
;
; Format:
;   Source letter shapes in ROM, one bit per pixel. Each record has nine rows of one to seven bits, preceded by width
;   padding bits skipped by the reader. The pixel rows are packed consecutively in the bitstream. Padding between
;   records makes the low three address bits equal width, as required by GlyphPointers and ReadGlyph.
;
; Use:
;   DecodeGlyphRows expands the bits into nine 16-bit rows; the native glyph writer turns those rows into 2bpp checklist
;   tiles in the font buffer.
org $20B800
GlyphPixels:
    db $00,$00,$00,$00,$00,$90,$99,$5B,$00,$00,$00,$00,$00,$00,$00,$17
    db $63,$74,$00,$00,$00,$60,$F9,$78,$00,$00,$00,$00,$00,$80,$49,$9A
    db $AA,$6C,$00,$00,$00,$E0,$13,$42,$08,$21,$00,$00,$00,$70,$99,$79
    db $E1,$00,$00,$00,$10,$71,$99,$79,$00,$06,$00,$00,$F0,$88,$8E,$F8
    db $00,$00,$00,$00,$00,$A0,$8D,$88,$00,$00,$00,$00,$F0,$88,$8E,$88
    db $00,$00,$00,$88,$2E,$49,$00,$00,$00,$00,$00,$00,$80,$A8,$9D,$99
    db $00,$00,$00,$00,$00,$20,$EE,$5A,$63,$8C,$00,$00,$00,$00,$00,$00
    db $00,$C0,$9A,$4E,$26,$93,$00,$00,$00,$00,$00,$00,$00,$00,$80,$13
    db $81,$20,$18,$39,$00,$00,$00,$00,$00,$00,$00,$00,$00,$A0,$9D,$99
    db $00,$00,$00,$00,$46,$C5,$00,$00,$00,$00,$00,$00,$00,$C0,$45,$E8
    db $42,$74,$00,$00,$00,$00,$00,$00,$00,$FE,$00,$00,$40,$F4,$44,$34
    db $00,$00,$00,$00,$00,$00,$80,$18,$6B,$55,$00,$00,$00,$60,$F9,$78
    db $00,$00,$00,$00,$00,$00,$80,$36,$E3,$6C,$00,$00,$E0,$99,$9E,$E9
    db $00,$F4,$00,$00,$00,$80,$CB,$18,$A3,$E4,$00,$00
assert pc() == $20B8DC

; DrawOptionalShadow
;
; Purpose:
;   Skips native shadow generation for checklist glyphs and retains the English translation's shadow routine for every
;   other caller.
;
; Inputs:
;   Entered by JSR at $00A6E3 with eight-bit A and sixteen-bit X/Y. DB=00, D=0. Native glyph-row scratch is at $10..$19.
;
; Stack layout:
;   The native writer saves P, A, X, and Y: seven bytes. The JSR to this helper adds two bytes. Its caller's two-byte
;   return address is therefore at $0A,S. ChecklistGlyphReturn-1 is the address pushed by the JSR to $00A611 in
;   DecodeGlyphRows; both calls execute in bank 00.
;
; Returns:
;   Checklist call: RTS resumes at $00A6E6 without generating a shadow. Other calls: JMP enters the original English
;   shadow routine at $00FFA0, which returns through the same JSR frame. A remains eight bits.
;
; Clobbers:
;   A and arithmetic flags. For ordinary text, $00FFA0 modifies glyph scratch and writes shadow pixels. X/Y and stack
;   depth are preserved. The native instruction following this call resets A to sixteen bits.
assert read3($00A6E3) == $FFA020
org $00A6E3
    jsr.w DrawOptionalShadow

%AssertRomFill($00FC07, $00FC16, $FF)
org $00FC07
DrawOptionalShadow:
    rep.b #$20
    lda $0A,s
    cmp.w #ChecklistGlyphReturn-1
    sep.b #$20
    beq SkipGlyphShadow
    jmp.w $FFA0
SkipGlyphShadow:
    rts
assert pc() == $00FC16
