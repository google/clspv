; RUN: clspv-opt %s -o %t.ll --passes=simplify-pointer-bitcast
; RUN: FileCheck %s < %t.ll

; Indirect CallInsts have a null getCalledFunction(). SimplifyPointerBitcastPass
; and BitcastUtils must guard against null callees when inspecting or folding
; GEPs based on a pointer returned by an indirect call.

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

; CHECK-LABEL: @indirect_call_gep_from_gep(
; CHECK-NEXT:   %p = call ptr addrspace(1) %fn()
; CHECK-NEXT:   [[add:%[^ ]+]] = add i32 %n, 4
; CHECK-NEXT:   [[outer:%[^ ]+]] = lshr i32 [[add]], 2
; CHECK-NEXT:   [[lane:%[^ ]+]] = and i32 [[add]], 3
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr <4 x i32>, ptr addrspace(1) %p, i32 [[outer]], i32 [[lane]]
; CHECK-NEXT:   store i32 1, ptr addrspace(1) [[gep]], align 4
; CHECK-NEXT:   ret void
define spir_kernel void @indirect_call_gep_from_gep(ptr %fn, i32 %n) {
  %p = call ptr addrspace(1) %fn()
  %g1 = getelementptr <4 x i32>, ptr addrspace(1) %p, i32 1
  %g2 = getelementptr i32, ptr addrspace(1) %g1, i32 %n
  store i32 1, ptr addrspace(1) %g2, align 4
  ret void
}

; CHECK-LABEL: @indirect_call_upgradeable_gep(
; CHECK-NEXT:   %p = call ptr addrspace(1) %fn()
; CHECK-NEXT:   [[gep:%[^ ]+]] = getelementptr i32, ptr addrspace(1) %p, i32 1
; CHECK-NEXT:   [[v:%[^ ]+]] = load i32, ptr addrspace(1) [[gep]], align 4
; CHECK-NEXT:   store i32 [[v]], ptr addrspace(1) %out, align 4
; CHECK-NEXT:   ret void
define spir_kernel void @indirect_call_upgradeable_gep(ptr %fn, ptr addrspace(1) %out) {
  %p = call ptr addrspace(1) %fn()
  %g = getelementptr i8, ptr addrspace(1) %p, i32 4
  %v = load i32, ptr addrspace(1) %g, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
