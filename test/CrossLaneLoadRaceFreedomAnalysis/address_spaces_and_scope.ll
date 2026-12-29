; RUN: clspv-opt %s --passes="print<clspv-cross-lane-load-race-freedom>" -o %t.ll 2> %t.out.txt
; RUN: FileCheck %s < %t.out.txt

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@const_table = internal addrspace(1) constant [4 x i32] [i32 1, i32 2, i32 3, i32 4], align 4
@local_buf = internal addrspace(3) global [64 x i32] zeroinitializer, align 4

; Constant AS and constant globals are always race-free; private and generic
; loads are conservatively MAY_RACE; clean kernel global/local loads are
; RACE_FREE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'kernel_as_cases' (layout=portable):
; CHECK: BB %entry:
; CHECK-NEXT: [RACE_FREE]  %c_load = load i32, ptr addrspace(2) %cbuf
; CHECK-NEXT: [RACE_FREE]  %const_gv_load = load i32, ptr addrspace(1) %const_gep
; CHECK-NEXT: [RACE_FREE]  %g_load = load i32, ptr addrspace(1) %gbuf
; CHECK-NEXT: [RACE_FREE]  %l_load = load i32, ptr addrspace(3) @local_buf
; CHECK-NEXT: [MAY_RACE]  %p_load = load i32, ptr %priv
; CHECK-NEXT: [MAY_RACE]  %gen_load = load i32, ptr addrspace(4) %genbuf
define spir_kernel void @kernel_as_cases(ptr addrspace(1) %gbuf, ptr addrspace(2) %cbuf, ptr addrspace(4) %genbuf, i32 %idx) {
entry:
  %priv = alloca i32, align 4
  %c_load = load i32, ptr addrspace(2) %cbuf, align 4
  %const_gep = getelementptr [4 x i32], ptr addrspace(1) @const_table, i32 0, i32 %idx
  %const_gv_load = load i32, ptr addrspace(1) %const_gep, align 4
  %g_load = load i32, ptr addrspace(1) %gbuf, align 4
  %l_load = load i32, ptr addrspace(3) @local_buf, align 4
  %p_load = load i32, ptr %priv, align 4
  %gen_load = load i32, ptr addrspace(4) %genbuf, align 4
  ret void
}

; Non-kernel functions conservatively report MAY_RACE for global/local loads
; because caller writes are invisible, while constant AS and constant globals
; remain RACE_FREE.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'helper_scope' (layout=portable):
; CHECK: BB %entry:
; CHECK-NEXT: [RACE_FREE]  %c_load = load i32, ptr addrspace(2) %cbuf
; CHECK-NEXT: [RACE_FREE]  %const_gv_load = load i32, ptr addrspace(1) @const_table
; CHECK-NEXT: [MAY_RACE]  %g_load = load i32, ptr addrspace(1) %gbuf
; CHECK-NEXT: [MAY_RACE]  %l_load = load i32, ptr addrspace(3) @local_buf
define spir_func void @helper_scope(ptr addrspace(1) %gbuf, ptr addrspace(2) %cbuf) {
entry:
  %c_load = load i32, ptr addrspace(2) %cbuf, align 4
  %const_gv_load = load i32, ptr addrspace(1) @const_table, align 4
  %g_load = load i32, ptr addrspace(1) %gbuf, align 4
  %l_load = load i32, ptr addrspace(3) @local_buf, align 4
  ret void
}

; Volatile and atomic loads are never race-free, even in __constant or clean
; __global/__local memory.
; CHECK-LABEL: CrossLaneLoadRaceFreedomInfo for function 'volatile_and_atomic_loads' (layout=portable):
; CHECK: BB %entry:
; CHECK-NEXT: [MAY_RACE]  %c_vol = load volatile i32, ptr addrspace(2) %cbuf
; CHECK-NEXT: [MAY_RACE]  %c_atom = load atomic i32, ptr addrspace(2) %cbuf monotonic
; CHECK-NEXT: [MAY_RACE]  %g_vol = load volatile i32, ptr addrspace(1) %gbuf
; CHECK-NEXT: [MAY_RACE]  %g_atom = load atomic i32, ptr addrspace(1) %gbuf monotonic
; CHECK-NEXT: [MAY_RACE]  %l_vol = load volatile i32, ptr addrspace(3) @local_buf
; CHECK-NEXT: [MAY_RACE]  %l_atom = load atomic i32, ptr addrspace(3) @local_buf monotonic
define spir_kernel void @volatile_and_atomic_loads(ptr addrspace(1) %gbuf, ptr addrspace(2) %cbuf) {
entry:
  %c_vol = load volatile i32, ptr addrspace(2) %cbuf, align 4
  %c_atom = load atomic i32, ptr addrspace(2) %cbuf monotonic, align 4
  %g_vol = load volatile i32, ptr addrspace(1) %gbuf, align 4
  %g_atom = load atomic i32, ptr addrspace(1) %gbuf monotonic, align 4
  %l_vol = load volatile i32, ptr addrspace(3) @local_buf, align 4
  %l_atom = load atomic i32, ptr addrspace(3) @local_buf monotonic, align 4
  ret void
}
