; Original diagnostic for the Game Boy Color's RP infrared port.
; Each cartridge sends on A, logs received edges to battery RAM, and shows
; dark blue when ready, red after sending, and green after receiving.

DEF rP1 EQU $ff00
DEF rLCDC EQU $ff40
DEF rLY EQU $ff44
DEF rRP EQU $ff56
DEF rBGPI EQU $ff68
DEF rBGPD EQU $ff69

DEF model EQU $a000
DEF edges EQU $a001
DEF lit EQU $a002
DEF sent EQU $a003
DEF rawPort EQU $a004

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
    ld [$4000], a
    ld hl, edges
    ld [hli], a
    ld [hli], a
    ld [hli], a
    ld [hl], a
    ld a, $c0
    ldh [rRP], a
    ldh a, [rRP]
    ld [rawPort], a
    cp $ff
    jr z, monochrome
    ld a, $43                ; CGB
    ld [model], a
    jr video
monochrome:
    ld a, $44                ; DMG
    ld [model], a

video:
    call wait_vblank
    xor a
    ldh [rLCDC], a
    ld hl, $8000
    ld b, 16
blank_tile:
    ld [hli], a
    dec b
    jr nz, blank_tile
    ld de, ir_tiles
    ld b, 32
copy_tiles:
    ld a, [de]
    inc de
    ld [hli], a
    dec b
    jr nz, copy_tiles
    ld hl, $9800
    ld bc, 1024
clear_map:
    xor a
    ld [hli], a
    dec bc
    ld a, b
    or c
    jr nz, clear_map
    ld hl, $98e9
    ld a, 1
    ld [hli], a
    inc a
    ld [hl], a
    ld a, $e4
    ldh [$ff47], a
    ld a, $82
    ldh [rBGPI], a
    ld a, $ff
    ldh [rBGPD], a
    ld a, $7f
    ldh [rBGPD], a
    ld de, $3405
    call write_color
    ld a, $91
    ldh [rLCDC], a
    ld a, $10
    ldh [rP1], a

main_loop:
    ldh a, [rP1]
    bit 0, a
    jr z, emit
    ldh a, [rRP]
    bit 1, a                 ; RP bit 1 is low while incoming light is sensed.
    jr nz, dark
    ld a, [lit]
    and a
    jr nz, main_loop
    inc a
    ld [lit], a
    ld hl, edges
    ld a, [hl]
    cp $ff
    jr z, main_loop
    inc [hl]
    ld a, [hl]
    cp 1
    jr nz, main_loop
    ld de, $0325
    call vblank_color
    jr main_loop
dark:
    xor a
    ld [lit], a
    jr main_loop

emit:
    ld a, [sent]
    and a
    jr nz, pulse
    inc a
    ld [sent], a
    xor a
    ld [lit], a
    ld de, $043f
    call vblank_color
pulse:
    ; Pulse instead of holding the LED on. The hardware receiver recovers
    ; between pulses, and each guest receives its own LED when sensing.
    ld a, $c1
    ldh [rRP], a
    call pulse_delay
    ld a, $c0
    ldh [rRP], a
    call pulse_delay
    jr main_loop
pulse_delay:
    ld b, 0
.tick:
    dec b
    jr nz, .tick
    ret

vblank_color:
    call wait_vblank
write_color:
    ld a, $80
    ldh [rBGPI], a
    ld a, e
    ldh [rBGPD], a
    ld a, d
    ldh [rBGPD], a
    ret

wait_vblank:
    ldh a, [rLY]
    cp 144
    jr nc, wait_vblank
.line:
    ldh a, [rLY]
    cp 144
    jr c, .line
    ret

ir_tiles:
    db $3c,0,$18,0,$18,0,$18,0,$18,0,$18,0,$3c,0,0,0
    db $78,0,$44,0,$44,0,$78,0,$50,0,$48,0,$44,0,0,0
