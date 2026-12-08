; RUN: clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 --fp16 --fp64 --signed-zero-inf-nan-preserve=32
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s < %t.spvasm
; RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

; Vulkan only allows preserving NaN, Inf and signed zeros for the widths the
; device supports, which are the ones listed in -signed-zero-inf-nan-preserve.
; Only fp32 is listed, so the other widths do not require it (NotNaN | NotInf |
; NSZ = 7), and an instruction level mode must not drop those flags.

; CHECK-DAG: OpExecutionModeId {{.*}} FPFastMathDefault %half %uint_7
; CHECK-DAG: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_0
; CHECK-DAG: OpExecutionModeId {{.*}} FPFastMathDefault %double %uint_7
; CHECK-DAG: OpDecorate [[hmul:%[a-zA-Z0-9_]+]] FPFastMathMode NotNaN|NotInf|NSZ|AllowContract
; CHECK-DAG: OpDecorate [[fmul:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate [[dmul:%[a-zA-Z0-9_]+]] FPFastMathMode NotNaN|NotInf|NSZ|AllowContract
; CHECK-NOT: FPFastMathMode
; CHECK-DAG: [[hmul]] = OpFMul %half
; CHECK-DAG: [[fmul]] = OpFMul %float
; CHECK-DAG: [[dmul]] = OpFMul %double

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

define spir_kernel void @k(ptr addrspace(1) %f, ptr addrspace(1) %h, ptr addrspace(1) %d) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
entry:
  %fx = load float, ptr addrspace(1) %f
  %hx = load half, ptr addrspace(1) %h
  %dx = load double, ptr addrspace(1) %d
  %fm = fmul contract float %fx, %fx
  %hm = fmul contract half %hx, %hx
  %dm = fmul contract double %dx, %dx
  store float %fm, ptr addrspace(1) %f
  store half %hm, ptr addrspace(1) %h
  store double %dm, ptr addrspace(1) %d
  ret void
}

!0 = !{i32 1, i32 1, i32 1}
!1 = !{!"none", !"none", !"none"}
!2 = !{!"float*", !"half*", !"double*"}
!3 = !{!"", !"", !""}
