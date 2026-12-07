; RUN: not clspv -x ir %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.4 --signed-zero-inf-nan-preserve=32 2>&1 | FileCheck %s

; CHECK: error: -spv-khr-float-controls2 is incompatible with the SignedZeroInfNanPreserve execution mode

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
