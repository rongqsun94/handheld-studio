; Original Game Boy Printer diagnostic. Press A to send one page.
; The picture on the LCD previews the tile payload, independently of the printer.

DEF rP1 EQU $ff00
DEF rSB EQU $ff01
DEF rSC EQU $ff02
DEF rLCDC EQU $ff40
DEF rLY EQU $ff44
DEF rBGP EQU $ff47
DEF rBGPI EQU $ff68
DEF rBGPD EQU $ff69
DEF state EQU $a000
DEF sent EQU $a001

SECTION "Header", ROM0[$100]
    nop
    jp start
    ds $150 - @, 0

SECTION "Program", ROM0[$150]
start:
    di
    ld a, $0a
    ld [$0000], a
    xor a
    ld [state], a
    ld [sent], a

    call wait_vblank
    xor a
    ldh [rLCDC], a
    ld hl, TileImage
    ld de, $8000
    ld bc, TileImageEnd - TileImage
.copy_tiles:
    ld a, [hli]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, .copy_tiles

    ld b, 16
    xor a
.blank_tile:
    ld [de], a
    inc de
    dec b
    jr nz, .blank_tile

    ld hl, $9800
    ld bc, 1024
.blank_map:
    ld a, 200
    ld [hli], a
    dec bc
    ld a, b
    or c
    jr nz, .blank_map

    ld hl, $9880
    ld c, 10
    ld d, 0
.tile_row:
    ld b, 20
.tile_column:
    ld a, d
    ld [hli], a
    inc d
    dec b
    jr nz, .tile_column
    ld a, l
    add 12
    ld l, a
    jr nc, .next_row
    inc h
.next_row:
    dec c
    jr nz, .tile_row

    ld a, $e4
    ldh [rBGP], a
    ld a, $80
    ldh [rBGPI], a
    ld hl, LCDPalette
    ld b, 8
.palette:
    ld a, [hli]
    ldh [rBGPD], a
    dec b
    jr nz, .palette
    ld a, $91
    ldh [rLCDC], a

    ld a, $10
    ldh [rP1], a
    ld a, $50
    ld [state], a
.wait_a:
    ldh a, [rP1]
    bit 0, a
    jr nz, .wait_a

    ld hl, PrinterStream
    ld bc, PrinterStreamEnd - PrinterStream
.send:
    ld a, [hli]
    ldh [rSB], a
    ld a, $81
    ldh [rSC], a
.busy:
    ldh a, [rSC]
    bit 7, a
    jr nz, .busy
    dec bc
    ld a, b
    or c
    jr nz, .send

    ld hl, sent
    inc [hl]
.wait_release:
    ldh a, [rP1]
    bit 0, a
    jr z, .wait_release
    jr .wait_a

wait_vblank:
    ldh a, [rLY]
    cp 144
    jr c, wait_vblank
    ret

LCDPalette:
    dw $73ff, $49f8, $2d4e, $1483

TileImage:
    INCBIN "gb-printer-tiles.bin"
TileImageEnd:
PrinterStream:
    INCBIN "gb-printer-stream.bin"
PrinterStreamEnd:
