; RUN: clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.4 --signed-zero-inf-nan-preserve=32
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s --implicit-check-not=SignedZeroInfNanPreserve < %t.spvasm
; RUN: spirv-val --target-env vulkan1.2 %t.spv

; The SignedZeroInfNanPreserve execution mode is not allowed with
; SPV_KHR_float_controls2. Preserving them is expressed by not setting NotNaN,
; NotInf and NSZ in FPFastMathDefault.

; CHECK: OpCapability FloatControls2
; CHECK: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_0

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

define spir_kernel void @k(ptr addrspace(1) %o) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
entry:
  store float 0.0, ptr addrspace(1) %o
  ret void
}

!0 = !{i32 1}
!1 = !{!"none"}
!2 = !{!"float*"}
!3 = !{!""}
