.syntax unified
.arm

.section .rom_header, "ax"
.global romEntry
romEntry:
    b start
    .space 0xbc

.section .text.start, "ax"
start:
    msr cpsr_c, #0xdf
    ldr sp, =0x03007f00
    ldr r0, =_iwram_load
    ldr r1, =_iwram_start
    ldr r2, =_iwram_end
    bl copyWords
    ldr r0, =_data_load
    ldr r1, =_data_start
    ldr r2, =_data_end
    bl copyWords
    ldr r0, =_bss_start
    ldr r1, =_bss_end
    mov r2, #0
zeroBss:
    cmp r0, r1
    strlo r2, [r0], #4
    blo zeroBss
    bl rfuMain
hang:
    b hang

copyWords:
    cmp r1, r2
    ldrlo r3, [r0], #4
    strlo r3, [r1], #4
    blo copyWords
    bx lr

.global memset
.type memset, %function
memset:
    mov r3, r0
fillBytes:
    cmp r2, #0
    strbne r1, [r3], #1
    subne r2, r2, #1
    bne fillBytes
    bx lr
.size memset, . - memset

.global memcpy
.type memcpy, %function
memcpy:
    mov r3, r0
copyBytes:
    cmp r2, #0
    ldrbne ip, [r1], #1
    strbne ip, [r3], #1
    subne r2, r2, #1
    bne copyBytes
    bx lr
.size memcpy, . - memcpy
