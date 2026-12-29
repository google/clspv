; RUN: clspv-opt %s -o %t.ll --passes=simplify-pointer-bitcast
; RUN: FileCheck %s < %t.ll

; Regression tests verifying that SimplifyPointerBitcastPass does not enter
; infinite ping-pong loops between runOnImplicitGEP and runOnPHIFromGEP or
; runOnUpgradeableConstantCasts when canonical object GEPs feed pointer PHIs.

target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv64-unknown-vulkan"

@a = internal addrspace(3) global [64 x i32] undef, align 4

declare ptr addrspace(2) @_Z14clspv.resource.1(i32, i32, i32, i32, i32, i32, { [0 x i32] })
declare ptr addrspace(3) @_Z11clspv.local.3(i32, [0 x i32])

; Constant-index GV GEP feeding a narrower i8 PHI must not be rewritten to i8
; by runOnPHIFromGEP (which would ping-pong infinitely with runOnImplicitGEP).
; CHECK-LABEL: define spir_kernel void @loop_local_gv_const_gep_char(
; CHECK: entry:
; CHECK-NEXT: %start = getelementptr [64 x i32], ptr addrspace(3) @a, i32 0, i32 1
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NEXT: %x = phi ptr addrspace(3) [ %start, %entry ], [ %next, %loop ]
; CHECK-NEXT: %v = load i8, ptr addrspace(3) %x, align 1
; CHECK-NEXT: %next = getelementptr i8, ptr addrspace(3) %x, i64 1
define spir_kernel void @loop_local_gv_const_gep_char(ptr addrspace(1) %out, i1 %cond) {
entry:
  %start = getelementptr [64 x i32], ptr addrspace(3) @a, i32 0, i32 1
  br label %loop

loop:
  %x = phi ptr addrspace(3) [ %start, %entry ], [ %next, %loop ]
  %v = load i8, ptr addrspace(3) %x, align 1
  %next = getelementptr i8, ptr addrspace(3) %x, i64 1
  br i1 %cond, label %loop, label %exit

exit:
  store i8 %v, ptr addrspace(1) %out, align 1
  ret void
}

; Constant-index clspv.resource GEP feeding a narrower i8 PHI must also not
; ping-pong with GEPCastList in runOnImplicitGEP.
; CHECK-LABEL: define spir_kernel void @loop_resource_const_gep_char(
; CHECK: entry:
; CHECK-NEXT: %res = call ptr addrspace(2) @_Z14clspv.resource.1
; CHECK-NEXT: %start = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 1
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NEXT: %x = phi ptr addrspace(2) [ %start, %entry ], [ %next, %loop ]
; CHECK-NEXT: %v = load i8, ptr addrspace(2) %x, align 1
; CHECK-NEXT: %next = getelementptr i8, ptr addrspace(2) %x, i64 1
define spir_kernel void @loop_resource_const_gep_char(ptr addrspace(1) %out, i1 %cond) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %start = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 1
  br label %loop

loop:
  %x = phi ptr addrspace(2) [ %start, %entry ], [ %next, %loop ]
  %v = load i8, ptr addrspace(2) %x, align 1
  %next = getelementptr i8, ptr addrspace(2) %x, i64 1
  br i1 %cond, label %loop, label %exit

exit:
  store i8 %v, ptr addrspace(1) %out, align 1
  ret void
}

; Constant-index clspv.local GEP feeding a narrower i8 PHI with reversed PHI
; incoming operand order must not ping-pong with GEPCastList in
; runOnImplicitGEP.
; CHECK-LABEL: define spir_kernel void @loop_local_arg_const_gep_char_reversed_phi(
; CHECK: entry:
; CHECK-NEXT: %loc = call ptr addrspace(3) @_Z11clspv.local.3
; CHECK-NEXT: %start = getelementptr [0 x i32], ptr addrspace(3) %loc, i32 0, i32 1
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NEXT: %x = phi ptr addrspace(3) [ %next, %loop ], [ %start, %entry ]
; CHECK-NEXT: %v = load i8, ptr addrspace(3) %x, align 1
; CHECK-NEXT: %next = getelementptr i8, ptr addrspace(3) %x, i64 1
define spir_kernel void @loop_local_arg_const_gep_char_reversed_phi(ptr addrspace(1) %out, i1 %cond) {
entry:
  %loc = call ptr addrspace(3) @_Z11clspv.local.3(i32 3, [0 x i32] zeroinitializer)
  %start = getelementptr [0 x i32], ptr addrspace(3) %loc, i32 0, i32 1
  br label %loop

loop:
  %x = phi ptr addrspace(3) [ %next, %loop ], [ %start, %entry ]
  %v = load i8, ptr addrspace(3) %x, align 1
  %next = getelementptr i8, ptr addrspace(3) %x, i64 1
  br i1 %cond, label %loop, label %exit

exit:
  store i8 %v, ptr addrspace(1) %out, align 1
  ret void
}

; Same-size float load on a PHI defined by a canonical GV GEP and an i32 GEP
; must not be rewritten to float by runOnUpgradeableConstantCasts (which would
; ping-pong with runOnImplicitGEP).
; CHECK-LABEL: define spir_kernel void @loop_local_gv_const_gep_float(
; CHECK: entry:
; CHECK-NEXT: %start = getelementptr [64 x i32], ptr addrspace(3) @a, i32 0, i32 0
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NEXT: %x = phi ptr addrspace(3) [ %start, %entry ], [ %next, %loop ]
; CHECK-NEXT: %v = load float, ptr addrspace(3) %x, align 4
; CHECK-NEXT: %next = getelementptr i32, ptr addrspace(3) %x, i64 1
define spir_kernel void @loop_local_gv_const_gep_float(ptr addrspace(1) %out, i1 %cond) {
entry:
  %start = getelementptr [64 x i32], ptr addrspace(3) @a, i32 0, i32 0
  br label %loop

loop:
  %x = phi ptr addrspace(3) [ %start, %entry ], [ %next, %loop ]
  %v = load float, ptr addrspace(3) %x, align 4
  %next = getelementptr i32, ptr addrspace(3) %x, i64 1
  br i1 %cond, label %loop, label %exit

exit:
  store float %v, ptr addrspace(1) %out, align 4
  ret void
}

; Wider i64 load on a PHI defined by a canonical GV GEP and an i32 GEP must not
; be upgraded to i64 by runOnUpgradeableConstantCasts (which would ping-pong
; with runOnImplicitGEP).
; CHECK-LABEL: define spir_kernel void @loop_local_gv_const_gep_long(
; CHECK: entry:
; CHECK-NEXT: %start = getelementptr [64 x i32], ptr addrspace(3) @a, i32 0, i32 0
; CHECK-NEXT: br label %loop
; CHECK: loop:
; CHECK-NEXT: %x = phi ptr addrspace(3) [ %start, %entry ], [ %next, %loop ]
; CHECK-NEXT: %v = load i64, ptr addrspace(3) %x, align 8
; CHECK-NEXT: %next = getelementptr i32, ptr addrspace(3) %x, i64 2
define spir_kernel void @loop_local_gv_const_gep_long(ptr addrspace(1) %out, i1 %cond) {
entry:
  %start = getelementptr [64 x i32], ptr addrspace(3) @a, i32 0, i32 0
  br label %loop

loop:
  %x = phi ptr addrspace(3) [ %start, %entry ], [ %next, %loop ]
  %v = load i64, ptr addrspace(3) %x, align 8
  %next = getelementptr i32, ptr addrspace(3) %x, i64 2
  br i1 %cond, label %loop, label %exit

exit:
  store i64 %v, ptr addrspace(1) %out, align 8
  ret void
}
