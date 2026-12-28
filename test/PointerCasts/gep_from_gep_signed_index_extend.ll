; RUN: clspv-opt %s -o %t.ll --passes=simplify-pointer-bitcast
; RUN: FileCheck %s < %t.ll

; In LLVM IR, GEP indices narrower than the pointer index width are
; sign-extended. Combining an i32 GEP index (constant negative, dynamic, or
; produced by GoThroughTypeAtOffset for a negative byte offset) with an i64
; dynamic index must sign-extend the i32 operand rather than zero-extending it.

target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv64-unknown-vulkan"

@struct_mem = internal addrspace(3) global { i32, [64 x i32] } undef, align 4

; CHECK-LABEL: @struct_array_neg_i32_const(
; CHECK-NEXT:   [[idx:%[^ ]+]] = add i64 -1, %n
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 [[idx]]
; CHECK-NEXT:   [[v:%[^ ]+]] = load i32, ptr addrspace(3) [[gep]], align 4
; CHECK-NEXT:   store i32 [[v]], ptr addrspace(1) %out, align 4
; CHECK-NEXT:   ret void
define spir_kernel void @struct_array_neg_i32_const(ptr addrspace(1) %out, i64 %n) {
  %base = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 %n
  %p = getelementptr i32, ptr addrspace(3) %base, i32 -1
  %v = load i32, ptr addrspace(3) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: @struct_array_i32_dyn(
; CHECK-NEXT:   [[sext:%[^ ]+]] = sext i32 %off to i64
; CHECK-NEXT:   [[idx:%[^ ]+]] = add i64 [[sext]], %n
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 [[idx]]
; CHECK-NEXT:   [[v:%[^ ]+]] = load i32, ptr addrspace(3) [[gep]], align 4
; CHECK-NEXT:   store i32 [[v]], ptr addrspace(1) %out, align 4
; CHECK-NEXT:   ret void
define spir_kernel void @struct_array_i32_dyn(ptr addrspace(1) %out, i64 %n, i32 %off) {
  %base = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 %n
  %p = getelementptr i32, ptr addrspace(3) %base, i32 %off
  %v = load i32, ptr addrspace(3) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: @struct_array_neg_byte_offset(
; CHECK-NEXT:   [[idx:%[^ ]+]] = add i64 -1, %n
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 [[idx]]
; CHECK-NEXT:   [[v:%[^ ]+]] = load i32, ptr addrspace(3) [[gep]], align 4
; CHECK-NEXT:   store i32 [[v]], ptr addrspace(1) %out, align 4
; CHECK-NEXT:   ret void
define spir_kernel void @struct_array_neg_byte_offset(ptr addrspace(1) %out, i64 %n) {
  %base = getelementptr { i32, [64 x i32] }, ptr addrspace(3) @struct_mem, i32 0, i32 1, i64 %n
  %p = getelementptr i8, ptr addrspace(3) %base, i64 -4
  %v = load i32, ptr addrspace(3) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
