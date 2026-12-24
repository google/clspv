; RUN: clspv-opt %s -o %t.ll --passes=simplify-pointer-bitcast
; RUN: FileCheck %s < %t.ll

; Regression tests for SimplifyPointerBitcastPass::runOnImplicitCasts and
; BitcastUtils::GetIdxsForTyFromOffset when computing GEP indices relative to a
; GEP into a GlobalVariable or AllocaInst, or when indexing a GlobalVariable
; with an element type other than its own value type.

target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv64-unknown-vulkan"

@mem = internal addrspace(3) global [65 x i32] undef, align 4
@vec_mem = internal addrspace(3) global [16 x <4 x i32>] undef, align 16
@struct_mem = internal addrspace(3) global { i32, [64 x i32] } undef, align 4

; CHECK-LABEL: @local_array_offset_float(
; CHECK-NEXT:   [[idx1:%[^ ]+]] = add i64 %n, 1
; CHECK-NEXT:   [[gep1:%[^ ]+]] = getelementptr [65 x i32], ptr addrspace(3) @mem, i32 0, i64 [[idx1]]
; CHECK-NEXT:   store float 1.000000e+00, ptr addrspace(3) [[gep1]], align 4
; CHECK-NEXT:   [[idx2:%[^ ]+]] = add i64 %m, 1
; CHECK-NEXT:   [[gep2:%[^ ]+]] = getelementptr [65 x i32], ptr addrspace(3) @mem, i32 0, i64 [[idx2]]
; CHECK-NEXT:   [[v:%[^ ]+]] = load float, ptr addrspace(3) [[gep2]], align 4
; CHECK-NEXT:   store float [[v]], ptr addrspace(1) %out, align 4
; CHECK-NEXT:   ret void
define spir_kernel void @local_array_offset_float(ptr addrspace(1) %out, i64 %n, i64 %m) {
  %p = getelementptr float, ptr addrspace(3) getelementptr inbounds (i8, ptr addrspace(3) @mem, i64 4), i64 %n
  store float 1.0, ptr addrspace(3) %p, align 4
  %q = getelementptr float, ptr addrspace(3) getelementptr inbounds (i8, ptr addrspace(3) @mem, i64 4), i64 %m
  %v = load float, ptr addrspace(3) %q, align 4
  store float %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: @alloca_array_offset_float(
; CHECK-NEXT:   %arr = alloca [65 x i32], align 4
; CHECK-NEXT:   [[idx1:%[^ ]+]] = add i64 %n, 1
; CHECK-NEXT:   [[gep1:%[^ ]+]] = getelementptr [65 x i32], ptr %arr, i32 0, i64 [[idx1]]
; CHECK-NEXT:   store float 1.000000e+00, ptr [[gep1]], align 4
; CHECK-NEXT:   [[idx2:%[^ ]+]] = add i64 %m, 1
; CHECK-NEXT:   [[gep2:%[^ ]+]] = getelementptr [65 x i32], ptr %arr, i32 0, i64 [[idx2]]
; CHECK-NEXT:   [[v:%[^ ]+]] = load float, ptr [[gep2]], align 4
; CHECK-NEXT:   store float [[v]], ptr addrspace(1) %out, align 4
; CHECK-NEXT:   ret void
define spir_kernel void @alloca_array_offset_float(ptr addrspace(1) %out, i64 %n, i64 %m) {
  %arr = alloca [65 x i32], align 4
  %base = getelementptr [65 x i32], ptr %arr, i32 0, i32 1
  %p = getelementptr float, ptr %base, i64 %n
  store float 1.0, ptr %p, align 4
  %q = getelementptr float, ptr %base, i64 %m
  %v = load float, ptr %q, align 4
  store float %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: @local_vec_array_offset_vec2(
; CHECK-NEXT:   [[shl:%[^ ]+]] = shl i64 %n, 1
; CHECK-NEXT:   [[outer:%[^ ]+]] = lshr i64 [[shl]], 2
; CHECK-NEXT:   [[lane:%[^ ]+]] = and i64 [[shl]], 3
; CHECK-NEXT:   [[idx:%[^ ]+]] = add i64 [[outer]], 1
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr [16 x <4 x i32>], ptr addrspace(3) @vec_mem, i32 0, i64 [[idx]], i64 [[lane]]
; CHECK-NEXT:   [[v:%[^ ]+]] = load <2 x float>, ptr addrspace(3) [[gep]], align 8
; CHECK-NEXT:   store <2 x float> [[v]], ptr addrspace(1) %out, align 8
; CHECK-NEXT:   ret void
define spir_kernel void @local_vec_array_offset_vec2(ptr addrspace(1) %out, i64 %n) {
  %base = getelementptr [16 x <4 x i32>], ptr addrspace(3) @vec_mem, i32 0, i32 1
  %p = getelementptr <2 x float>, ptr addrspace(3) %base, i64 %n
  %v = load <2 x float>, ptr addrspace(3) %p, align 8
  store <2 x float> %v, ptr addrspace(1) %out, align 8
  ret void
}

; CHECK-LABEL: @local_struct_array_offset_float(
; CHECK-NEXT:   [[idx:%[^ ]+]] = add i64 %n, 1
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 [[idx]]
; CHECK-NEXT:   store float 1.000000e+00, ptr addrspace(3) [[gep]], align 4
; CHECK-NEXT:   ret void
define spir_kernel void @local_struct_array_offset_float(i64 %n) {
  %p = getelementptr float, ptr addrspace(3) getelementptr inbounds (i8, ptr addrspace(3) @struct_mem, i64 8), i64 %n
  store float 1.0, ptr addrspace(3) %p, align 4
  ret void
}

; CHECK-LABEL: @local_array_phi_narrower(
; CHECK: bb1:
; CHECK-NEXT:   [[shl:%[^ ]+]] = shl i64 %n, 1
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr i16, ptr addrspace(3) @mem, i64 [[shl]]
; CHECK-NEXT:   br label %merge
; CHECK: merge:
; CHECK-NEXT:   %phi = phi ptr addrspace(3) [ %p2, %bb2 ], [ [[gep]], %bb1 ]
define spir_kernel void @local_array_phi_narrower(ptr addrspace(1) %out, ptr addrspace(3) %arg, i64 %n, i1 %c) {
entry:
  br i1 %c, label %bb1, label %bb2

bb1:
  %p1 = getelementptr [65 x i32], ptr addrspace(3) @mem, i32 0, i64 %n
  br label %merge

bb2:
  %p2 = getelementptr i16, ptr addrspace(3) %arg, i64 2
  br label %merge

merge:
  %phi = phi ptr addrspace(3) [ %p2, %bb2 ], [ %p1, %bb1 ]
  %v = load i16, ptr addrspace(3) %phi, align 2
  store i16 %v, ptr addrspace(1) %out, align 2
  ret void
}
