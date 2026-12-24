; RUN: clspv -x=ir --physical-storage-buffers --arch=spir64 --spv-version=1.5 %s -o %t.psb.spv
; RUN: spirv-dis %t.psb.spv -o %t.psb.spvasm
; RUN: FileCheck %s < %t.psb.spvasm
; RUN: spirv-val --target-env vulkan1.2 %t.psb.spv

; RUN: clspv -x=ir --arch=spir64 %s -o %t.spv
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s < %t.spvasm
; RUN: spirv-val --target-env vulkan1.0 %t.spv

; Accessing a __local [65 x i32] array as float through a constant byte offset
; and a dynamic index must preserve both dynamic indices (%n + 1 and %m + 1)
; instead of dropping them to constant index 1.

; CHECK-DAG: [[uint:%[^ ]+]] = OpTypeInt 32 0
; CHECK-DAG: [[uint_65:%[^ ]+]] = OpConstant [[uint]] 65
; CHECK-DAG: [[arr:%[^ ]+]] = OpTypeArray [[uint]] [[uint_65]]
; CHECK-DAG: [[ptr_arr:%[^ ]+]] = OpTypePointer Workgroup [[arr]]
; CHECK-DAG: [[ptr_uint:%[^ ]+]] = OpTypePointer Workgroup [[uint]]
; CHECK-DAG: [[ulong:%[^ ]+]] = OpTypeInt 64 0
; CHECK-DAG: [[ulong_1:%[^ ]+]] = OpConstant [[ulong]] 1
; CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
; CHECK-DAG: [[uint_one_f:%[^ ]+]] = OpConstant [[uint]] 1065353216
; CHECK-DAG: [[mem:%[^ ]+]] = OpVariable [[ptr_arr]] Workgroup

; CHECK: [[n_plus_1:%[^ ]+]] = OpIAdd [[ulong]] {{%[^ ]+}} [[ulong_1]]
; CHECK: [[p:%[^ ]+]] = OpAccessChain [[ptr_uint]] [[mem]] [[n_plus_1]]
; CHECK: OpStore [[p]] [[uint_one_f]] Aligned 4
; CHECK: [[m_plus_1:%[^ ]+]] = OpIAdd [[ulong]] {{%[^ ]+}} [[ulong_1]]
; CHECK: [[q:%[^ ]+]] = OpAccessChain [[ptr_uint]] [[mem]] [[m_plus_1]]
; CHECK: [[ld:%[^ ]+]] = OpLoad [[uint]] [[q]] Aligned 4
; CHECK: [[v:%[^ ]+]] = OpBitcast [[float]] [[ld]]
; CHECK: OpStore {{%[^ ]+}} [[v]] Aligned 4

target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv64-unknown-vulkan"

@mem = internal addrspace(3) global [65 x i32] undef, align 4

define spir_kernel void @k(ptr addrspace(1) %out, i64 %n, i64 %m) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 {
  %p = getelementptr float, ptr addrspace(3) getelementptr inbounds (i8, ptr addrspace(3) @mem, i64 4), i64 %n
  store float 1.0, ptr addrspace(3) %p, align 4
  %q = getelementptr float, ptr addrspace(3) getelementptr inbounds (i8, ptr addrspace(3) @mem, i64 4), i64 %m
  %v = load float, ptr addrspace(3) %q, align 4
  store float %v, ptr addrspace(1) %out, align 4
  ret void
}

!0 = !{i32 1, i32 0, i32 0}
!1 = !{!"none", !"none", !"none"}
!2 = !{!"float*", !"long", !"long"}
!3 = !{!"", !"", !""}
