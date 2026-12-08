; RUN: clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 --signed-zero-inf-nan-preserve=32 -cl-finite-math-only
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s < %t.spvasm
; RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

; -cl-finite-math-only takes precedence over -signed-zero-inf-nan-preserve:
; NotNaN | NotInf (3) is set for fp32 even though it is listed, and kept by
; the instruction level mode.

; CHECK: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_3
; CHECK: OpDecorate {{.*}} FPFastMathMode NotNaN|NotInf|AllowContract
; CHECK-NOT: FPFastMathMode

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

define spir_kernel void @k(ptr addrspace(1) %f) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
entry:
  %x = load float, ptr addrspace(1) %f
  %m = fmul contract float %x, %x
  store float %m, ptr addrspace(1) %f
  ret void
}

!0 = !{i32 1}
!1 = !{!"none"}
!2 = !{!"float*"}
!3 = !{!""}
