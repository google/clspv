; RUN: rm -f %t.spv
; RUN: not clspv -x=ir -arch=spirv64 %s -o %t.spv 2>&1 | FileCheck %s
; RUN: not spirv-dis %t.spv 2>&1 | FileCheck %s --check-prefix=NOFILE

; CHECK: error: linking module flags 'EnableSplitLTOUnit': IDs have conflicting values
; NOFILE: error: file does not exist

target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv64-unknown-vulkan"

define spir_kernel void @foo(ptr addrspace(1) %out) {
  store i32 42, ptr addrspace(1) %out, align 4
  ret void
}

!llvm.module.flags = !{!0}
!0 = !{i32 1, !"EnableSplitLTOUnit", i32 0}
