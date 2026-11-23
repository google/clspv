; RUN: clspv-opt %s -o %t.ll --passes=spirv-producer -producer-out-file %t.spv
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck %s < %t.spvasm

; In LLVM IR input via `-x=ir` individual instructions can be
; be marked as contractable. This test checks these per instruction
; properties are honored, independent of
; -cl-mad-enable/-cl-unsafe-math-optimizations, and that an
; unmarked multiply/add pair elsewhere in the same kernel is unaffected.

; The `mul.contract`/`add.contract` instruction pair must not get NoContraction,
; and must not be rewritten to an explicit Fma either
; CHECK-NOT: OpExtInst %{{.*}} %{{.*}} Fma
; CHECK: OpDecorate [[mul_plain:%[a-zA-Z0-9_]+]] NoContraction
; CHECK: OpDecorate [[add_plain:%[a-zA-Z0-9_]+]] NoContraction
; CHECK-NOT: NoContraction

; CHECK: [[mul_contract:%[a-zA-Z0-9_]+]] = OpFMul
; CHECK: OpFAdd %{{.*}} [[mul_contract]]

; The unmarked pair keeps its precision ordering.
; CHECK: [[mul_plain]] = OpFMul
; CHECK: [[add_plain]] = OpFAdd %{{.*}} [[mul_plain]]

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv32-unknown-vulkan"

@__spirv_GlobalInvocationId = local_unnamed_addr addrspace(5) global <3 x i32> zeroinitializer
@__spirv_WorkgroupSize = local_unnamed_addr addrspace(8) global <3 x i32> zeroinitializer

define spir_kernel void @test(ptr addrspace(1) %out1, ptr addrspace(1) %out2, ptr addrspace(1) %a, ptr addrspace(1) %b, ptr addrspace(1) %c, ptr addrspace(1) %p, ptr addrspace(1) %q, ptr addrspace(1) %w) !kernel_arg_addr_space !0 !kernel_arg_access_qual !1 !kernel_arg_type !2 !kernel_arg_base_type !2 !kernel_arg_type_qual !3 !kernel_arg_name !4 !clspv.pod_args_impl !5 {
entry:
  %r0 = call ptr addrspace(1) @_Z14clspv.resource.0(i32 0, i32 0, i32 0, i32 0, i32 0, i32 0, { [0 x float] } zeroinitializer)
  %r1 = call ptr addrspace(1) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x float] } zeroinitializer)
  %r2 = call ptr addrspace(1) @_Z14clspv.resource.2(i32 0, i32 2, i32 0, i32 2, i32 2, i32 0, { [0 x float] } zeroinitializer)
  %r3 = call ptr addrspace(1) @_Z14clspv.resource.3(i32 0, i32 3, i32 0, i32 3, i32 3, i32 0, { [0 x float] } zeroinitializer)
  %r4 = call ptr addrspace(1) @_Z14clspv.resource.4(i32 0, i32 4, i32 0, i32 4, i32 4, i32 0, { [0 x float] } zeroinitializer)
  %r5 = call ptr addrspace(1) @_Z14clspv.resource.5(i32 0, i32 5, i32 0, i32 5, i32 5, i32 0, { [0 x float] } zeroinitializer)
  %r6 = call ptr addrspace(1) @_Z14clspv.resource.6(i32 0, i32 6, i32 0, i32 6, i32 6, i32 0, { [0 x float] } zeroinitializer)
  %r7 = call ptr addrspace(1) @_Z14clspv.resource.7(i32 0, i32 7, i32 0, i32 7, i32 7, i32 0, { [0 x float] } zeroinitializer)

  %gep.a = getelementptr { [0 x float] }, ptr addrspace(1) %r2, i32 0, i32 0, i32 0
  %gep.b = getelementptr { [0 x float] }, ptr addrspace(1) %r3, i32 0, i32 0, i32 0
  %gep.c = getelementptr { [0 x float] }, ptr addrspace(1) %r4, i32 0, i32 0, i32 0
  %la = load float, ptr addrspace(1) %gep.a, align 4
  %lb = load float, ptr addrspace(1) %gep.b, align 4
  %lc = load float, ptr addrspace(1) %gep.c, align 4

  ; A single source expression such as `a * b + c`, where both operations are contractable.
  %mul.contract = fmul contract float %la, %lb
  %add.contract = fadd contract float %mul.contract, %lc

  %gep.out1 = getelementptr { [0 x float] }, ptr addrspace(1) %r0, i32 0, i32 0, i32 0
  store float %add.contract, ptr addrspace(1) %gep.out1, align 4

  %gep.p = getelementptr { [0 x float] }, ptr addrspace(1) %r5, i32 0, i32 0, i32 0
  %gep.q = getelementptr { [0 x float] }, ptr addrspace(1) %r6, i32 0, i32 0, i32 0
  %gep.w = getelementptr { [0 x float] }, ptr addrspace(1) %r7, i32 0, i32 0, i32 0
  %lp = load float, ptr addrspace(1) %gep.p, align 4
  %lq = load float, ptr addrspace(1) %gep.q, align 4
  %lw = load float, ptr addrspace(1) %gep.w, align 4

  ; A multiply reused by two different expressions, so no contractable flag is set
  %mul.plain = fmul float %lp, %lq
  %add.plain = fadd float %mul.plain, %lw

  %gep.out2 = getelementptr { [0 x float] }, ptr addrspace(1) %r1, i32 0, i32 0, i32 0
  store float %add.plain, ptr addrspace(1) %gep.out2, align 4

  ret void
}

declare ptr addrspace(1) @_Z14clspv.resource.0(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.1(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.2(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.3(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.4(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.5(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.6(i32, i32, i32, i32, i32, i32, { [0 x float] })
declare ptr addrspace(1) @_Z14clspv.resource.7(i32, i32, i32, i32, i32, i32, { [0 x float] })

!0 = !{i32 1, i32 1, i32 1, i32 1, i32 1, i32 1, i32 1, i32 1}
!1 = !{!"none", !"none", !"none", !"none", !"none", !"none", !"none", !"none"}
!2 = !{!"float*", !"float*", !"float*", !"float*", !"float*", !"float*", !"float*", !"float*"}
!3 = !{!"", !"", !"", !"", !"", !"", !"", !""}
!4 = !{!"out1", !"out2", !"a", !"b", !"c", !"p", !"q", !"w"}
!5 = !{i32 2}
