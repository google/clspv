; RUN: clspv-opt %s --passes="print<clspv-cross-lane-load-race-freedom>" -o %t.ll 2> %t.portable.txt
; RUN: FileCheck %s --check-prefix=PORTABLE < %t.portable.txt
; RUN: clspv-opt %s --passes="print<clspv-cross-lane-load-race-freedom>" -coopmat-layout=packed32-row-ac-col-b -o %t.ll 2> %t.packed.txt
; RUN: FileCheck %s --check-prefix=PACKED < %t.packed.txt

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@local_buf = internal addrspace(3) global [64 x i32] zeroinitializer, align 4

declare spir_func void @_Z7barrierj(i32)
declare spir_func void @_Z17sub_group_barrierj(i32)
declare spir_func void @spirv.op.224(i32, i32, i32, i32)

; Local RAW without barrier -> MAY_RACE.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'local_raw_no_barrier' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @local_raw_no_barrier() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Local RAW and WAR separated by local-fencing barriers -> RACE_FREE.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'local_fenced_raw_and_war' (layout=portable):
; PORTABLE: [RACE_FREE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @local_fenced_raw_and_war() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  call spir_func void @_Z7barrierj(i32 1)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  call spir_func void @_Z17sub_group_barrierj(i32 1)
  store i32 %v, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Barrier with global-only fence (2) does not synchronize local writes.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'local_wrong_fence' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @local_wrong_fence() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  call spir_func void @_Z7barrierj(i32 2)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Lowered SPIR-V OpControlBarrier (opcode=224, exec=ScopeSubgroup(3),
; mem=ScopeWorkgroup(2), semantics=AcqRel(8)|WorkgroupMemory(256)=264) evaluated
; via constant arithmetic/select/icmp expressions -> RACE_FREE.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'spirv_op_barrier_const_expr' (layout=portable):
; PORTABLE: [RACE_FREE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @spirv_op_barrier_const_expr() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %cmp = icmp eq i32 1, 1
  %wg_mask = select i1 %cmp, i32 256, i32 0
  %sem = or i32 %wg_mask, 8
  call spir_func void @spirv.op.224(i32 224, i32 3, i32 2, i32 %sem)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Lowered SPIR-V OpControlBarrier whose semantics expression exceeds the
; evalConstU32 depth limit (> 12) is conservatively not recognized -> MAY_RACE.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'spirv_op_barrier_too_deep' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @spirv_op_barrier_too_deep() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %d1 = or i32 264, 0
  %d2 = or i32 %d1, 0
  %d3 = or i32 %d2, 0
  %d4 = or i32 %d3, 0
  %d5 = or i32 %d4, 0
  %d6 = or i32 %d5, 0
  %d7 = or i32 %d6, 0
  %d8 = or i32 %d7, 0
  %d9 = or i32 %d8, 0
  %d10 = or i32 %d9, 0
  %d11 = or i32 %d10, 0
  %d12 = or i32 %d11, 0
  %d13 = or i32 %d12, 0
  call spir_func void @spirv.op.224(i32 224, i32 3, i32 2, i32 %d13)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Non-32-bit constant expressions feeding barrier flags are evaluated at their
; exact IR bit width (preventing false equality after 32-bit truncation, avoiding
; assertions on >64-bit constants, and preserving narrow-width wrapping).
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'spirv_op_barrier_i64_trunc_no_false_eq' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @spirv_op_barrier_i64_trunc_no_false_eq() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %cmp = icmp eq i64 0, 4294967296
  %sem = select i1 %cmp, i32 264, i32 0
  call spir_func void @spirv.op.224(i32 224, i32 3, i32 2, i32 %sem)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'spirv_op_barrier_i128_no_assert' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @spirv_op_barrier_i128_no_assert() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %cmp = icmp eq i128 0, 18446744073709551616
  %sem = select i1 %cmp, i32 264, i32 0
  call spir_func void @spirv.op.224(i32 224, i32 3, i32 2, i32 %sem)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'spirv_op_barrier_i8_wrap_sub' (layout=portable):
; PORTABLE: [RACE_FREE]  %v = load i32, ptr addrspace(3) @local_buf
define spir_kernel void @spirv_op_barrier_i8_wrap_sub() {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %sub = sub i8 0, 1
  %cmp = icmp eq i8 %sub, -1
  %sem = select i1 %cmp, i32 264, i32 0
  call spir_func void @spirv.op.224(i32 224, i32 3, i32 2, i32 %sem)
  %v = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Forward WAR between distinct __global kernel arguments without noalias:
; MAY_RACE in portable layout, RACE_FREE in packed32-row-ac-col-b.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_war_distinct_no_restrict' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(1) %in
;
; PACKED-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_war_distinct_no_restrict' (layout=packed32-row-ac-col-b):
; PACKED: [RACE_FREE]  %v = load i32, ptr addrspace(1) %in
define spir_kernel void @global_war_distinct_no_restrict(ptr addrspace(1) %in, ptr addrspace(1) %out) {
entry:
  %v = load i32, ptr addrspace(1) %in, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; Forward WAR with noalias (restrict) on one argument -> RACE_FREE in both.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_war_distinct_restrict' (layout=portable):
; PORTABLE: [RACE_FREE]  %v = load i32, ptr addrspace(1) %in
;
; PACKED-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_war_distinct_restrict' (layout=packed32-row-ac-col-b):
; PACKED: [RACE_FREE]  %v = load i32, ptr addrspace(1) %in
define spir_kernel void @global_war_distinct_restrict(ptr addrspace(1) noalias %in, ptr addrspace(1) %out) {
entry:
  %v = load i32, ptr addrspace(1) %in, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; Forward WAR to the same __global argument -> MAY_RACE in both layouts.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_war_same_arg' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(1) %buf
;
; PACKED-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_war_same_arg' (layout=packed32-row-ac-col-b):
; PACKED: [MAY_RACE]  %v = load i32, ptr addrspace(1) %buf
define spir_kernel void @global_war_same_arg(ptr addrspace(1) noalias %buf) {
entry:
  %v = load i32, ptr addrspace(1) %buf, align 4
  %gep = getelementptr i32, ptr addrspace(1) %buf, i32 1
  store i32 %v, ptr addrspace(1) %gep, align 4
  ret void
}

; Backward RAW is always conservative even with distinct noalias __global args.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_raw_distinct_restrict' (layout=portable):
; PORTABLE: [MAY_RACE]  %v = load i32, ptr addrspace(1) %in
;
; PACKED-LABEL: CrossLaneLoadRaceFreedomInfo for function 'global_raw_distinct_restrict' (layout=packed32-row-ac-col-b):
; PACKED: [MAY_RACE]  %v = load i32, ptr addrspace(1) %in
define spir_kernel void @global_raw_distinct_restrict(ptr addrspace(1) noalias %in, ptr addrspace(1) noalias %out) {
entry:
  store i32 7, ptr addrspace(1) %out, align 4
  %v = load i32, ptr addrspace(1) %in, align 4
  ret void
}

; Store to __local does not conflict with __global load, while store to generic
; addrspace(4) conflicts with __global load.
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'cross_as_stores' (layout=portable):
; PORTABLE: [RACE_FREE]  %g_after_local = load i32, ptr addrspace(1) %in
; PORTABLE-LABEL: CrossLaneLoadRaceFreedomInfo for function 'generic_store_conflicts' (layout=portable):
; PORTABLE: [MAY_RACE]  %g_after_gen = load i32, ptr addrspace(1) %in
define spir_kernel void @cross_as_stores(ptr addrspace(1) %in) {
entry:
  store i32 1, ptr addrspace(3) @local_buf, align 4
  %g_after_local = load i32, ptr addrspace(1) %in, align 4
  ret void
}

define spir_kernel void @generic_store_conflicts(ptr addrspace(1) %in, ptr addrspace(4) %gen) {
entry:
  store i32 1, ptr addrspace(4) %gen, align 4
  %g_after_gen = load i32, ptr addrspace(1) %in, align 4
  ret void
}
