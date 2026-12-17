.syntax unified
.arm
.section .text

.ifdef LINK_RTC_SIDE
  .if LINK_RTC_SIDE == 0
    .equ BANK_ZERO, 0x2a
    .equ BANK_ONE, 0x73
    .equ INITIAL_HOUR, 0x19
    .equ INITIAL_MINUTE, 0x14
  .else
    .equ BANK_ZERO, 0x5c
    .equ BANK_ONE, 0x17
    .equ INITIAL_HOUR, 0x08
    .equ INITIAL_MINUTE, 0x32
  .endif
.else
  .equ BANK_ZERO, 0x2a
  .equ BANK_ONE, 0x73
.endif

.macro call destination
    mov lr, pc
    b \destination
.endm

    ldr sp, =0x03007e00
    ldr r0, =0x04000000
    ldr r1, =0x0403
    strh r1, [r0]              @ Mode 3, BG2
    ldr r4, =0x080000c4        @ RTC GPIO data, direction, read enable
.ifdef LINK_RTC_SIDE
    ldr r5, =0x06000000 + (16 * 240 + 16) * 2 @ Keep readings inside the player border
.else
    ldr r5, =0x06000000        @ First video scanline reports the RTC
.endif
    ldr r6, =0x0e000000        @ Flash bank select address
    ldr r7, =0x0e000123        @ Flash test byte and adjacent test mode
.ifdef LINK_RTC_SIDE
    mov r9, #0                 @ Link wait state for the paired diagnostic
.endif
    mov r1, #31
    strh r1, [r5]              @ Red until both banks can be read or programmed
    call wait_frame
    call wait_frame
    call wait_frame

    mov r0, #0
    call select_flash_bank
    ldrb r0, [r7]
    cmp r0, #255
    beq fresh_flash
    cmp r0, #BANK_ZERO
    bne failed
    ldrb r8, [r7, #1]
    mov r0, #1
    call select_flash_bank
    ldrb r0, [r7]
    cmp r0, #BANK_ONE
    bne failed
    cmp r8, #0x51
    beq write_time_if_needed
    cmp r8, #0x52
    beq write_control_if_needed
    b report_calendar

fresh_flash:
    mov r1, #BANK_ZERO
    call program_flash_byte
    mov r0, #1
    call select_flash_bank
    mov r1, #BANK_ONE
    call program_flash_byte
    mov r0, #0x26             @ RTC date/time write, 2021-06-02 19:14:20
    adr r1, date_and_time
    mov r2, #7
    call write_rtc
    b report_calendar

write_time_if_needed:
    mov r0, #0xc6
    call begin_read
    call receive_rtc_byte
    call end_rtc
    cmp r0, #0x40             @ Skip after the changed clock is loaded on cold boot
    bne report_calendar
    mov r0, #0x66             @ RTC time write, preserves the date
    adr r1, time_only
    mov r2, #3
    call write_rtc
    mov r0, #0x46
    adr r1, hour_24
    mov r2, #1
    call write_rtc
    b report_calendar

write_control_if_needed:
    mov r0, #0xc6
    call begin_read
    call receive_rtc_byte
    call end_rtc
    cmp r0, #0x48
    bne report_calendar
    mov r0, #0x46             @ Change 24-hour mode to 12-hour mode without flash writes
    adr r1, hour_12
    mov r2, #1
    call write_rtc

report_calendar:
    mov r0, #0xc6             @ Control register followed by 7 calendar bytes
    call begin_read
    call receive_rtc_byte
    mov r3, #2
    call put_byte
    call end_rtc
    mov r0, #0xa6             @ RTC date/time read, current time
    call begin_read
    mov r3, #4
read_calendar:
    call receive_rtc_byte
    call put_byte
    add r3, r3, #2
    cmp r3, #18
    bne read_calendar
    call end_rtc
    ldr r0, =0x03e0
    strh r0, [r5]             @ Green after one complete report
.ifdef LINK_RTC_SIDE
    call link_rtc_tick
.endif
    call wait_frame
    b report_calendar

failed:
    b failed

wait_frame:
    ldr r0, =0x04000004
wait_visible:
    ldrh r1, [r0]
    tst r1, #1
    bne wait_visible
wait_blank:
    ldrh r1, [r0]
    tst r1, #1
    beq wait_blank
    bx lr

select_flash_bank:
    push {r0, lr}
    mov r0, #0xb0
    call flash_command
    pop {r0, lr}
    strb r0, [r6]
    bx lr

program_flash_byte:
    push {r1, lr}
    mov r0, #0xa0
    call flash_command
    pop {r1, lr}
    strb r1, [r7]
wait_flash:
    ldrb r0, [r7]
    cmp r0, r1
    bne wait_flash
    bx lr

flash_command:
    ldr r2, =0x0e005555
    ldr r3, =0x0e002aaa
    mov r1, #0xaa
    strb r1, [r2]
    mov r1, #0x55
    strb r1, [r3]
    strb r0, [r2]
    bx lr

begin_rtc:
    mov r1, #1
    strh r1, [r4, #4]         @ Make GPIO readable
    mov r1, #7
    strh r1, [r4, #2]         @ CS, SIO, and SCK are outputs for the command
    mov r1, #1
    strh r1, [r4]
    mov r1, #5
    strh r1, [r4]
    b send_rtc_byte

end_rtc:
    mov r1, #1
    strh r1, [r4]             @ Deassert CS
    bx lr

write_rtc:
    push {r9, r10, lr}
    mov r9, r1
    mov r10, r2
    call begin_rtc
send_rtc_data:
    ldrb r0, [r9], #1
    call send_rtc_byte
    subs r10, r10, #1
    bne send_rtc_data
    call end_rtc
    pop {r9, r10, pc}

begin_read:
    push {lr}
    call begin_rtc
    mov r1, #5
    strh r1, [r4, #2]         @ Release SIO before reading the response
    pop {pc}

send_rtc_byte:
    mov r2, #8
send_rtc_bit:
    and r1, r0, #1
    mov r1, r1, lsl #1
    orr r1, r1, #4
    strh r1, [r4]             @ Update SIO while SCK is low
    orr r1, r1, #1
    strh r1, [r4]             @ RTC shifts in the bit on the rising edge
    mov r0, r0, lsr #1
    subs r2, r2, #1
    bne send_rtc_bit
    bx lr

receive_rtc_byte:
    mov r0, #0
    mov r2, #0
receive_rtc_bit:
    mov r1, #4
    strh r1, [r4]             @ RTC shifts out the bit on the falling edge
    ldrh r1, [r4]
    and r1, r1, #2
    mov r1, r1, lsr #1
    orr r0, r0, r1, lsl r2
    mov r1, #5
    strh r1, [r4]
    add r2, r2, #1
    cmp r2, #8
    bne receive_rtc_bit
    bx lr

put_byte:
    and r1, r0, #15           @ Low nibble in red, high nibble in green
    and r2, r0, #240
    orr r1, r1, r2, lsl #1
    strh r1, [r5, r3]
    bx lr

.ifdef LINK_RTC_SIDE
@ Use the RTC values observed above to arm a multiplayer transfer. Only a
@ successful exchange of both clock values may change either cartridge clock.
link_rtc_tick:
    push {lr}
    ldrh r0, [r5, #2]
    cmp r0, #0x80             @ 0x40 in the green nibble, unchanged control register
    bne link_done
    ldrh r0, [r5, #12]
    call get_byte
    cmp r0, #INITIAL_HOUR
    bne link_done
    ldrh r0, [r5, #14]
    call get_byte
    cmp r0, #INITIAL_MINUTE
    bne link_done
    ldr r3, =0x04000120
    cmp r9, #0
    bne link_check
    mov r1, #0
    strh r1, [r3, #0x14]      @ RCNT: serial mode
    ldr r1, =0x2003
    strh r1, [r3, #8]         @ SIOCNT: multiplayer at 115200
    ldr r1, =(INITIAL_HOUR << 8) | INITIAL_MINUTE
    strh r1, [r3, #10]        @ SIOMLT_SEND
    mov r9, #1
link_check:
    ldrh r0, [r3, #8]
    and r1, r0, #0x8c        @ Transfer completed, correct seat, cable ready
    cmp r1, #(8 + 4 * LINK_RTC_SIDE)
    bne link_done
    ldrh r1, [r3]
    ldr r2, =0x1914
    cmp r1, r2
    bne link_retry
    ldrh r1, [r3, #2]
    ldr r2, =0x0832
    cmp r1, r2
    bne link_retry
    mov r0, #0x66             @ TIME write, keep this cartridge's original date
    adr r1, link_time
    mov r2, #3
    call write_rtc
    mov r0, #0x46
    adr r1, link_control
    mov r2, #1
    call write_rtc
    b link_done
link_retry:
    tst r0, #4                @ Seat one starts a transfer after both consoles are ready
    orreq r0, r0, #0x80
    strheq r0, [r3, #8]
link_done:
    pop {pc}

get_byte:
    and r1, r0, #15
    and r0, r0, #0x1e0
    orr r0, r1, r0, lsr #1
    bx lr

date_and_time:
    .if LINK_RTC_SIDE == 0
    .byte 0x21, 0x06, 0x02, 0x03, INITIAL_HOUR, INITIAL_MINUTE, 0x20
link_time:
    .byte 0x21, 0x34, 0x05
link_control:
    .byte 0x48
    .else
    .byte 0x22, 0x03, 0x05, 0x06, INITIAL_HOUR, INITIAL_MINUTE, 0x20
link_time:
    .byte 0x05, 0x56, 0x05
link_control:
    .byte 0x08
    .endif
.else
date_and_time:
    .byte 0x21, 0x06, 0x02, 0x03, 0x19, 0x14, 0x20
.endif
.balign 4
time_only:
    .byte 0x15, 0x04, 0x05
.balign 4
hour_24:
    .byte 0x48
.balign 4
hour_12:
    .byte 0x08
.balign 4
.ltorg
