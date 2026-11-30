# Otogirisou Ending Tracker Patch

BPS patches that add an ending checklist to the bookmark menu in [ButThouMust's English v1.2 translation of Otogirisou](https://github.com/ButThouMust/otogirisou-english).

## Patches

These patches target the headerless English v1.2 ROMs listed below.

| Game | CRC32 | ASM Patch | BPS Patch | CHT Cheat |
|---|:---:|:---:|:---:|:---:|
| Otogirisou (English v1.2, Honorifics On) | `454D3B37` | [asm](Otogirisou%20%28English%20v1.2%29%20%28Ending%20Tracker%29.asm) | [bps](Otogirisou%20%28English%20v1.2%29%20%28Honorifics%20On%29%20%28Ending%20Tracker%29.bps) | [cht](Otogirisou%20%28English%20v1.2%29%20%28Ending%20Tracker%29.cht) |
| Otogirisou (English v1.2, Honorifics Off) | `FE6835F0` | [asm](Otogirisou%20%28English%20v1.2%29%20%28Ending%20Tracker%29.asm) | [bps](Otogirisou%20%28English%20v1.2%29%20%28Honorifics%20Off%29%20%28Ending%20Tracker%29.bps) | [cht](Otogirisou%20%28English%20v1.2%29%20%28Ending%20Tracker%29.cht) |

## Screenshot

![The Endings checklist on the bookmark screen](images/screenshot.png)

## Technical Details

* **Original Ending Flag Behavior:**

  The game stores ending flags separately for each bookmark. An ending is marked as reached by setting the three lowest bits of its corresponding flag to `001`. For some endings, the game sets the flag before the final pages or credits.

  Slots 1, 2, and 3 are the top, middle, and bottom bookmarks.

  Each save block contains a table of one-byte flags. The table begins `$03B6` bytes after the start of the save block. The game's flag-reading routine at `$02A630` adds the flag index to the table's starting address and returns the flag's three lowest bits.

  For example, Burning Coffin in slot 2 is at `$700BE6 + $03B6 + $002C = $700FC8`.

  | Save data | Flag index | Slot 1 SRAM address | Slot 2 SRAM address | Slot 3 SRAM address |
  |---|:---:|:---:|:---:|:---:|
  | Start of save block | — | `$700603` | `$700BE6` | `$7011C9` |
  | Burning Coffin | `$02C` | `$7009E5` | `$700FC8` | `$7015AB` |
  | Burning Basement | `$03B` | `$7009F4` | `$700FD7` | `$7015BA` |
  | Delusional | `$03F` | `$7009F8` | `$700FDB` | `$7015BE` |
  | Twins' Curse | `$135` | `$700AEE` | `$7010D1` | `$7016B4` |
  | Mother & Father | `$152` | `$700B0B` | `$7010EE` | `$7016D1` |
  | Fish Monster | `$06C` | `$700A25` | `$701008` | `$7015EB` |
  | Shadow | `$087` | `$700A40` | `$701023` | `$701606` |
  | Monster Curse | `$0C4` | `$700A7D` | `$701060` | `$701643` |
  | Monster Bloodlines | `$0FC` | `$700AB5` | `$701098` | `$70167B` |
  | Fireflies | `$18D` | `$700B46` | `$701129` | `$70170C` |

* **Checklist Implementation:**

  The patch adds **Endings** between **Start** and **Delete** in each populated bookmark's menu. The checklist uses the game's existing paper graphics and temporarily replaces the bookmark text tiles in the area covered by the checklist paper.

  * **Label preparation:**
    * During the title fade, the patch generates the heading and ending names using its own glyph data and the game's text drawing routines.
    * The resulting tiles are cached in working RAM (WRAM) for reuse. The game leaves this area unused during the title fade and bookmark selection.

  * **Checklist display:**
    * The bookmark text tiles covered by the checklist are copied to a second WRAM area before the checklist tiles replace them. The game leaves this area unused during bookmark selection.
    * The patch reads the selected bookmark's ending flags and draws cross-out lines through the names of endings marked as reached.
    * The modified tiles are transferred to the game's existing text graphics area in video RAM (VRAM), without requiring additional VRAM space.

  * **Closing:**
    * Pressing **B** restores the original bookmark text tiles in WRAM and VRAM.
    * The game's existing menu code clears the paper layer, removing the checklist background, and returns to bookmark selection.

* **Patch Scope:**

  Each patched ROM differs from its English v1.2 input in 1,100 bytes, including four header bytes for the checksum and its complement. The ROM size remains 1,572,864 bytes. Existing saves retain their format and progress. The cheat makes the same 1,096 changes outside the checksum fields in emulator memory.
