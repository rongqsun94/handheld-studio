SECTION "Header", ROM0[$100]
    nop
    jp start
    ds $150 - @, 0

SECTION "RTC test", ROM0[$150]
start:
    di
    ld a, $0a
    ld [$0000], a
    ld hl, $a000
    call capture
    call capture

    ; Stop the clock before writing the day high register. Restore the old
    ; halt bit when clearing carry so both running and stopped clocks are tested.
    ld a, $0c
    ld [$4000], a
    nop
    nop
    nop
    nop
    ld a, [$a000]
    ld e, a
    set 6, a
    ld [$a000], a
    res 7, e
    ld a, e
    ld [$a000], a
    call capture

    ; Put the verdict in battery RAM and mirror it to WRAM for state tests.
    ld [hl], $99
    ld hl, $a000
    ld de, $c000
    ld b, 16
.mirror:
    ld a, [hli]
    ld [de], a
    inc de
    dec b
    jr nz, .mirror
.idle:
    jr .idle

capture:
    xor a
    ld [$6000], a
    inc a
    ld [$6000], a
    ld c, $08
    ld b, 5
.register:
    ld a, c
    ld [$4000], a
    nop
    nop
    nop
    nop
    ld a, [$a000]
    ld d, a
    xor a
    ld [$4000], a
    ld a, d
    ld [hli], a
    inc c
    dec b
    jr nz, .register
    ret
