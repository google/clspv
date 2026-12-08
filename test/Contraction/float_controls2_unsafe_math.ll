; RUN: clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 -cl-unsafe-math-optimizations
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s < %t.spvasm
; RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

; An instruction level FPFastMathMode overrides FPFastMathDefault. Under
; -cl-unsafe-math-optimizations the default allows contract, reassoc, transform
; and recip (0x70008). Without -signed-zero-inf-nan-preserve it also allows
; NotNaN, NotInf and NSZ (0xF). No instruction may be decorated with a mode that
; would drop the other flags.

; CHECK: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_458767
; CHECK-NOT: FPFastMathMode
; CHECK-NOT: NoContraction
; CHECK: OpFMul
; CHECK: OpFAdd

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

define spir_kernel void @k(ptr addrspace(1) %o, ptr addrspace(1) %a, ptr addrspace(1) %b, ptr addrspace(1) %c) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
entry:
  %x = load float, ptr addrspace(1) %a
  %y = load float, ptr addrspace(1) %b
  %z = load float, ptr addrspace(1) %c
  %m = fmul fast float %x, %y
  %s = fadd contract float %m, %z
  store float %s, ptr addrspace(1) %o
  ret void
}

!0 = !{i32 1, i32 1, i32 1, i32 1}
!1 = !{!"none", !"none", !"none", !"none"}
!2 = !{!"float*", !"float*", !"float*", !"float*"}
!3 = !{!"", !"", !"", !""}
