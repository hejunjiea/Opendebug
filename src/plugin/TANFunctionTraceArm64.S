/*
 * TANFunctionTraceArm64 - 不改变 C 函数 ABI 的入口/返回 trampoline。
 *
 * 每个槽保存 x0-x8 与 q0-q7，调用纯 C 日志函数后恢复原始参数并跳到
 * substrate 返回的 trampoline。原始函数返回后再次保存结果寄存器并记录
 * leave，最后把返回值原样交还调用者。
 *
 * 只用于 arm64/arm64e；此文件不包含业务判断。
 */

    .text
    .p2align 4

    .macro TAN_C_TRACE_SLOT number
    .globl _TANFunctionTraceArm64Slot\number
_TANFunctionTraceArm64Slot\number:
    sub     sp, sp, #256
    stp     x19, x20, [sp, #0]
    stp     x29, x30, [sp, #16]
    stp     x0, x1, [sp, #32]
    stp     x2, x3, [sp, #48]
    stp     x4, x5, [sp, #64]
    stp     x6, x7, [sp, #80]
    str     x8, [sp, #96]
    stp     q0, q1, [sp, #112]
    stp     q2, q3, [sp, #144]
    stp     q4, q5, [sp, #176]
    stp     q6, q7, [sp, #208]

    mov     x19, sp
    add     x20, sp, #256
    mov     x0, #\number
    add     x1, x19, #32
    add     x2, x19, #112
    ldr     x3, [x19, #24]
    bl      _TANFunctionTraceEnter

    mov     x0, #\number
    bl      _TANFunctionTraceOrig
    mov     x9, x0

    ldp     x0, x1, [x19, #32]
    ldp     x2, x3, [x19, #48]
    ldp     x4, x5, [x19, #64]
    ldp     x6, x7, [x19, #80]
    ldr     x8, [x19, #96]
    ldp     q0, q1, [x19, #112]
    ldp     q2, q3, [x19, #144]
    ldp     q4, q5, [x19, #176]
    ldp     q6, q7, [x19, #208]

    mov     sp, x20
#if defined(__arm64e__)
    mov     x10, #0
    blraa   x9, x10
#else
    blr     x9
#endif
    sub     sp, sp, #256

    stp     x0, x1, [sp, #32]
    stp     x2, x3, [sp, #48]
    stp     x4, x5, [sp, #64]
    stp     x6, x7, [sp, #80]
    str     x8, [sp, #96]
    stp     q0, q1, [sp, #112]
    stp     q2, q3, [sp, #144]
    stp     q4, q5, [sp, #176]
    stp     q6, q7, [sp, #208]

    mov     x0, #\number
    add     x1, sp, #32
    add     x2, sp, #112
    bl      _TANFunctionTraceLeave

    ldp     x0, x1, [sp, #32]
    ldp     x2, x3, [sp, #48]
    ldp     x4, x5, [sp, #64]
    ldp     x6, x7, [sp, #80]
    ldr     x8, [sp, #96]
    ldp     q0, q1, [sp, #112]
    ldp     q2, q3, [sp, #144]
    ldp     q4, q5, [sp, #176]
    ldp     q6, q7, [sp, #208]
    ldp     x19, x20, [sp, #0]
    ldp     x29, x30, [sp, #16]
    add     sp, sp, #256
#if defined(__arm64e__)
    retab
#else
    ret
#endif
    .endm

    TAN_C_TRACE_SLOT 0
    TAN_C_TRACE_SLOT 1
    TAN_C_TRACE_SLOT 2
    TAN_C_TRACE_SLOT 3
    TAN_C_TRACE_SLOT 4
    TAN_C_TRACE_SLOT 5
    TAN_C_TRACE_SLOT 6
    TAN_C_TRACE_SLOT 7
    TAN_C_TRACE_SLOT 8
    TAN_C_TRACE_SLOT 9
    TAN_C_TRACE_SLOT 10
    TAN_C_TRACE_SLOT 11
    TAN_C_TRACE_SLOT 12
    TAN_C_TRACE_SLOT 13
    TAN_C_TRACE_SLOT 14
    TAN_C_TRACE_SLOT 15
