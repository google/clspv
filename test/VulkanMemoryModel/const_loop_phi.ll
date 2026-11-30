; RUN: clspv-opt %s -o %t.ll -producer-out-file %t.spv -vulkan-memory-model -spv-version=1.3 --passes=spirv-producer
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: spirv-val %t.spv --target-env vulkan1.1 --relax-logical-pointer
; RUN: FileCheck %s --check-prefixes=CHECK,VMM < %t.spvasm

; RUN: clspv-opt %s -o %t.ll -producer-out-file %t.spv --passes=spirv-producer
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: spirv-val %t.spv --target-env vulkan1.0 --relax-logical-pointer
; RUN: FileCheck %s --check-prefixes=CHECK,DEFAULT < %t.spvasm

; Verify eager GlobalConstArgSet propagation handles:
; 1. A loop header PHI whose entry value is poison and whose backedge GEP is
;    defined later in the loop body (and loaded from before the backedge GEP).
; 2. A Select directly referencing rehomed module-scope constant globals (NewGV).
; 3. A PHI directly referencing a rehomed global and null.

; VMM: OpCapability VulkanMemoryModel
; VMM: OpMemoryModel Logical Vulkan
; DEFAULT: OpMemoryModel Logical GLSL450

; CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
; CHECK-DAG: [[ptr_priv:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[uint]]
; CHECK-DAG: [[undef_priv:%[a-zA-Z0-9_]+]] = OpUndef [[ptr_priv]]
; CHECK-DAG: [[null_priv:%[a-zA-Z0-9_]+]] = OpConstantNull [[ptr_priv]]

; Direct-NewGV Select must be typed Private and load without NonPrivatePointer.
; CHECK: [[sel:%[a-zA-Z0-9_]+]] = OpSelect [[ptr_priv]]
; CHECK: OpLoad [[uint]] [[sel]] Aligned 4{{$}}

; Loop backedge PHI with poison entry must be typed Private and load without NonPrivatePointer.
; CHECK: [[loop_phi:%[a-zA-Z0-9_]+]] = OpPhi [[ptr_priv]] [[undef_priv]]
; CHECK: OpLoad [[uint]] [[loop_phi]] Aligned 4{{$}}

; PHI with null and direct NewGV must be typed Private and load without NonPrivatePointer.
; CHECK: [[null_phi:%[a-zA-Z0-9_]+]] = OpPhi [[ptr_priv]]
; CHECK: OpLoad [[uint]] [[null_phi]] Aligned 4{{$}}

; StorageBuffer store gets NonPrivatePointer under VMM.
; VMM: OpStore {{.*}} Aligned|NonPrivatePointer 4{{$}}
; DEFAULT: OpStore {{.*}} Aligned 4{{$}}

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@__spirv_WorkgroupSize = local_unnamed_addr addrspace(8) global <3 x i32> zeroinitializer
@kTable = internal addrspace(2) constant [4 x i32] [i32 10, i32 20, i32 30, i32 40], align 4
@kScalarA = internal addrspace(2) constant i32 100, align 4
@kScalarB = internal addrspace(2) constant i32 200, align 4

define dso_local spir_kernel void @test_const_loop_phi(ptr addrspace(1) nocapture align 4 %out) !clspv.pod_args_impl !0 {
entry:
  %res = call ptr addrspace(1) @_Z14clspv.resource.0(i32 0, i32 0, i32 0, i32 0, i32 0, i32 0, { [0 x i32] } zeroinitializer)
  %out_ptr = getelementptr { [0 x i32] }, ptr addrspace(1) %res, i32 0, i32 0, i32 0
  %n_ptr = getelementptr { [0 x i32] }, ptr addrspace(1) %res, i32 0, i32 0, i32 1
  %cond_ptr = getelementptr { [0 x i32] }, ptr addrspace(1) %res, i32 0, i32 0, i32 2
  %n = load i32, ptr addrspace(1) %n_ptr, align 4
  %cond = load i32, ptr addrspace(1) %cond_ptr, align 4
  %cmp_sel = icmp ne i32 %cond, 0
  %sel_ptr = select i1 %cmp_sel, ptr addrspace(2) @kScalarA, ptr addrspace(2) @kScalarB
  %sel_val = load i32, ptr addrspace(2) %sel_ptr, align 4
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i_next, %loop ]
  %p = phi ptr addrspace(2) [ poison, %entry ], [ %gep, %loop ]
  %acc = phi i32 [ %sel_val, %entry ], [ %acc_next, %loop ]
  %loaded = load i32, ptr addrspace(2) %p, align 4
  %acc_next = add i32 %acc, %loaded
  %idx = and i32 %i, 3
  %gep = getelementptr inbounds [4 x i32], ptr addrspace(2) @kTable, i32 0, i32 %idx
  %i_next = add nuw nsw i32 %i, 1
  %loop_cond = icmp slt i32 %i_next, %n
  br i1 %loop_cond, label %loop, label %after_loop

after_loop:
  br i1 %cmp_sel, label %then_bb, label %merge_bb

then_bb:
  br label %merge_bb

merge_bb:
  %null_phi = phi ptr addrspace(2) [ null, %after_loop ], [ @kScalarA, %then_bb ]
  %v2 = load i32, ptr addrspace(2) %null_phi, align 4
  %final = add i32 %acc_next, %v2
  store i32 %final, ptr addrspace(1) %out_ptr, align 4
  ret void
}

declare ptr addrspace(1) @_Z14clspv.resource.0(i32, i32, i32, i32, i32, i32, { [0 x i32] })

!0 = !{i32 2}
