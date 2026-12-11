; RUN: clspv-opt %s --passes="print<clspv-cross-lane-load-race-freedom>" -o %t.ll 2> %t.out.txt
; RUN: FileCheck %s < %t.out.txt

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@local_buf = internal addrspace(3) global [64 x i32] zeroinitializer, align 4

declare spir_func void @_Z7barrierj(i32)
declare spir_func i32 @_Z22get_sub_group_local_idv()
declare spir_func i32 @_Z17sub_group_shufflejj(i32, i32)
declare spir_func i32 @_Z3maxii(i32, i32)
declare spir_func void @inaccessible_mem_call() #0
declare spir_func void @unknown_writing_call(ptr addrspace(1))

attributes #0 = { memory(inaccessiblemem: readwrite) }

; Atomic RMW on the same AS conflicts -> MAY_RACE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'atomic_same_as' (layout=portable):
; CHECK: [MAY_RACE]  %v = load i32, ptr addrspace(1) %gbuf
define spir_kernel void @atomic_same_as(ptr addrspace(1) %gbuf) {
entry:
  %old = atomicrmw add ptr addrspace(1) %gbuf, i32 1 monotonic, align 4
  %v = load i32, ptr addrspace(1) %gbuf, align 4
  ret void
}

; Atomic RMW on a different AS does not conflict -> RACE_FREE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'atomic_other_as' (layout=portable):
; CHECK: [RACE_FREE]  %v = load i32, ptr addrspace(1) %gbuf
define spir_kernel void @atomic_other_as(ptr addrspace(1) %gbuf) {
entry:
  %old = atomicrmw add ptr addrspace(3) @local_buf, i32 1 monotonic, align 4
  %v = load i32, ptr addrspace(1) %gbuf, align 4
  ret void
}

; Allowlisted subgroup/pure builtins and inaccessible-memory-only calls do not
; conflict -> RACE_FREE; unknown potentially-writing call -> MAY_RACE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'allowlisted_calls' (layout=portable):
; CHECK: [RACE_FREE]  %v = load i32, ptr addrspace(1) %gbuf
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'unknown_call_conflicts' (layout=portable):
; CHECK: [MAY_RACE]  %v = load i32, ptr addrspace(1) %gbuf
define spir_kernel void @allowlisted_calls(ptr addrspace(1) %gbuf) {
entry:
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  %m = call spir_func i32 @_Z3maxii(i32 %lane, i32 4)
  call spir_func void @inaccessible_mem_call()
  %v = load i32, ptr addrspace(1) %gbuf, align 4
  %s = call spir_func i32 @_Z17sub_group_shufflejj(i32 %v, i32 %m)
  ret void
}

define spir_kernel void @unknown_call_conflicts(ptr addrspace(1) %gbuf) {
entry:
  call spir_func void @unknown_writing_call(ptr addrspace(1) %gbuf)
  %v = load i32, ptr addrspace(1) %gbuf, align 4
  ret void
}

; Cross-block loop RAW via backedge: unsynchronized write after load in loop
; body creates a RAW race on the next iteration -> MAY_RACE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'loop_backedge_race' (layout=portable):
; CHECK: BB %loop:
; CHECK-NEXT: [MAY_RACE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @loop_backedge_race(i32 %n) {
entry:
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  call spir_func void @_Z7barrierj(i32 1)
  store i32 %v, ptr addrspace(3) @local_buf, align 4
  %next = add i32 %i, 1
  %cmp = icmp slt i32 %next, %n
  br i1 %cmp, label %loop, label %exit

exit:
  ret void
}

; Adding a second local barrier after the store synchronizes both WAR and
; backedge RAW -> RACE_FREE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'loop_backedge_fenced' (layout=portable):
; CHECK: BB %loop:
; CHECK-NEXT: [RACE_FREE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @loop_backedge_fenced(i32 %n) {
entry:
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  call spir_func void @_Z7barrierj(i32 1)
  store i32 %v, ptr addrspace(3) @local_buf, align 4
  call spir_func void @_Z7barrierj(i32 1)
  %next = add i32 %i, 1
  %cmp = icmp slt i32 %next, %n
  br i1 %cmp, label %loop, label %exit

exit:
  ret void
}
