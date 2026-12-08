; RUN: clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 --signed-zero-inf-nan-preserve=32
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s --implicit-check-not="OpExtInst {{.*}} Fma" --implicit-check-not=NoContraction < %t.spvasm
; RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

; Per-instruction 'contract' flags are mapped to FPFastMathMode AllowContract.
; The default for every entry point only preserves NaN, Inf and signed zeros
; for fp32, so nothing else may contract, and NoContraction must never be
; emitted.

; CHECK: OpCapability FloatControls2
; CHECK: OpExtension "SPV_KHR_float_controls2"
; CHECK: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_0
; CHECK-DAG: OpDecorate [[mul:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate [[add:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate [[add2:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate [[sub:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate [[neg:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
; CHECK-NOT: FPFastMathMode

; CHECK: [[mul]] = OpFMul
; CHECK: [[add]] = OpFAdd {{.*}} [[mul]]
; CHECK: [[nomul:%[a-zA-Z0-9_]+]] = OpFMul
; CHECK: [[add2]] = OpFAdd {{.*}} [[nomul]] [[add]]
; CHECK: [[sub]] = OpFSub {{.*}} [[add2]]
; CHECK: [[neg]] = OpFNegate {{.*}} [[sub]]
; An fsub without the flag, and fdiv/frem even with it, are never decorated.
; CHECK: OpFSub
; CHECK: OpFDiv
; CHECK: OpFRem

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

define spir_kernel void @k(ptr addrspace(1) %o, ptr addrspace(1) %a, ptr addrspace(1) %b, ptr addrspace(1) %c) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
entry:
  %x = load float, ptr addrspace(1) %a
  %y = load float, ptr addrspace(1) %b
  %z = load float, ptr addrspace(1) %c
  %m = fmul contract float %x, %y
  %s = fadd contract float %m, %z
  %m2 = fmul float %x, %z
  %s2 = fadd contract float %m2, %s
  %s3 = fsub contract float %s2, %y
  %s4 = fneg contract float %s3
  %s5 = fsub float %s4, %x
  %s6 = fdiv contract float %s5, %y
  %s7 = frem contract float %s6, %z
  store float %s7, ptr addrspace(1) %o
  ret void
}

!0 = !{i32 1, i32 1, i32 1, i32 1}
!1 = !{!"none", !"none", !"none", !"none"}
!2 = !{!"float*", !"float*", !"float*", !"float*"}
!3 = !{!"", !"", !"", !""}
