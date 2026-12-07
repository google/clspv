; RUN: clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 --fp16 --fp64
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s < %t.spvasm
; RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

; A default is set for every float type used by the module, vectors included.

; CHECK-DAG: OpExecutionModeId {{.*}} FPFastMathDefault %half %uint_0
; CHECK-DAG: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_0
; CHECK-DAG: OpExecutionModeId {{.*}} FPFastMathDefault %double %uint_0
; CHECK-DAG: OpDecorate %{{.*}} FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate %{{.*}} FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate %{{.*}} FPFastMathMode AllowContract
; CHECK-DAG: OpDecorate %{{.*}} FPFastMathMode AllowContract
; CHECK-NOT: NoContraction

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

define spir_kernel void @k(ptr addrspace(1) %o, ptr addrspace(1) %v, ptr addrspace(1) %h, ptr addrspace(1) %d) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
entry:
  %x = load <4 x float>, ptr addrspace(1) %v
  %hx = load half, ptr addrspace(1) %h
  %dx = load double, ptr addrspace(1) %d
  %vm = fmul contract <4 x float> %x, %x
  %va = fadd contract <4 x float> %vm, %x
  %hm = fmul contract half %hx, %hx
  %ha = fadd contract half %hm, %hx
  %dm = fmul contract double %dx, %dx
  %da = fadd contract double %dm, %dx
  store <4 x float> %va, ptr addrspace(1) %o
  store half %ha, ptr addrspace(1) %h
  store double %da, ptr addrspace(1) %d
  ret void
}

!0 = !{i32 1, i32 1, i32 1, i32 1}
!1 = !{!"none", !"none", !"none", !"none"}
!2 = !{!"float4*", !"float4*", !"half*", !"double*"}
!3 = !{!"", !"", !"", !""}
