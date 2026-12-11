; RUN: clspv-opt %s --passes="print<clspv-subgroup-uniformity>" -o %t.ll 2> %t.out.txt
; RUN: FileCheck %s < %t.out.txt

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@__spirv_WorkgroupId = external addrspace(5) global <3 x i32>
@__spirv_LocalInvocationIndex = external addrspace(5) global i32
@local_arr = internal addrspace(3) global [64 x i32] zeroinitializer, align 4

declare spir_func i32 @_Z12get_group_idj(i32)
declare spir_func i32 @_Z16get_sub_group_idv()
declare spir_func i32 @_Z22get_sub_group_local_idv()
declare spir_func i32 @_Z3maxii(i32, i32)
declare spir_func float @_Z6fractfPf(float, ptr)
declare spir_func i32 @unknown_callee(i32)
declare i32 @llvm.smax.i32(i32, i32)

; CHECK-LABEL: SubgroupUniformityInfo for function 'kernel_values':
; CHECK: Arguments:
; CHECK-NEXT: [UNIFORM] ptr addrspace(1) %gbuf
; CHECK-NEXT: [UNIFORM] ptr addrspace(2) %cbuf
; CHECK-NEXT: [UNIFORM] ptr addrspace(4) %genbuf
; CHECK-NEXT: [UNIFORM] i32 %n
; CHECK: BB %entry [UNIFORM_CF]:
; CHECK: [DIVERGENT]  %priv = alloca i32, align 4
; CHECK: [UNIFORM]  %gid = call spir_func i32 @_Z12get_group_idj(i32 0)
; CHECK: [UNIFORM]  %sgid = call spir_func i32 @_Z16get_sub_group_idv()
; CHECK: [DIVERGENT]  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
; CHECK: [UNIFORM]  %sum_u = add i32 %gid, %n
; CHECK: [DIVERGENT]  %sum_d = add i32 %sum_u, %lane
; CHECK: [UNIFORM]  %pure_u = call spir_func i32 @_Z3maxii(i32 %sum_u, i32 %sgid)
; CHECK: [DIVERGENT]  %pure_d = call spir_func i32 @_Z3maxii(i32 %sum_u, i32 %lane)
; CHECK: [DIVERGENT]  %ptr_builtin = call spir_func float @_Z6fractfPf(float 1.000000e+00, ptr %priv)
; CHECK: [UNIFORM]  %intr_u = call i32 @llvm.smax.i32(i32 %sum_u, i32 %n)
; CHECK: [DIVERGENT]  %unk = call spir_func i32 @unknown_callee(i32 %n)
; CHECK: [UNIFORM]  %wg_load = load <3 x i32>, ptr addrspace(5) @__spirv_WorkgroupId
; CHECK: [DIVERGENT]  %lidx_load = load i32, ptr addrspace(5) @__spirv_LocalInvocationIndex
; CHECK: [UNIFORM]  %g_gep_u = getelementptr i32, ptr addrspace(1) %gbuf, i32 %sum_u
; CHECK: [UNIFORM]  %g_load_u = load i32, ptr addrspace(1) %g_gep_u
; CHECK: [DIVERGENT]  %g_gep_d = getelementptr i32, ptr addrspace(1) %gbuf, i32 %lane
; CHECK: [DIVERGENT]  %g_load_d = load i32, ptr addrspace(1) %g_gep_d
; CHECK: [DIVERGENT]  %g_vol = load volatile i32, ptr addrspace(1) %g_gep_u
; CHECK: [DIVERGENT]  %g_atom = load atomic i32, ptr addrspace(1) %g_gep_u monotonic
; CHECK: [UNIFORM]  %c_load = load i32, ptr addrspace(2) %cbuf
; CHECK: [UNIFORM]  %l_load = load i32, ptr addrspace(3) @local_arr
; CHECK: [DIVERGENT]  %p_load = load i32, ptr %priv
; CHECK: [DIVERGENT]  %gen_load = load i32, ptr addrspace(4) %genbuf
; CHECK: [DIVERGENT]  %add_undef = add i32 %n, undef
; CHECK: [DIVERGENT]  %add_poison = add i32 %n, poison
; CHECK: [DIVERGENT]  %frz_undef = freeze i32 undef
; CHECK: [DIVERGENT]  %frz_poison = freeze i32 poison
; CHECK: [UNIFORM]  %frz_u = freeze i32 %sum_u
define spir_kernel void @kernel_values(ptr addrspace(1) %gbuf, ptr addrspace(2) %cbuf, ptr addrspace(4) %genbuf, i32 %n) {
entry:
  %priv = alloca i32, align 4
  %gid = call spir_func i32 @_Z12get_group_idj(i32 0)
  %sgid = call spir_func i32 @_Z16get_sub_group_idv()
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  %sum_u = add i32 %gid, %n
  %sum_d = add i32 %sum_u, %lane
  %pure_u = call spir_func i32 @_Z3maxii(i32 %sum_u, i32 %sgid)
  %pure_d = call spir_func i32 @_Z3maxii(i32 %sum_u, i32 %lane)
  %ptr_builtin = call spir_func float @_Z6fractfPf(float 1.000000e+00, ptr %priv)
  %intr_u = call i32 @llvm.smax.i32(i32 %sum_u, i32 %n)
  %unk = call spir_func i32 @unknown_callee(i32 %n)
  %wg_load = load <3 x i32>, ptr addrspace(5) @__spirv_WorkgroupId, align 16
  %lidx_load = load i32, ptr addrspace(5) @__spirv_LocalInvocationIndex, align 4
  %g_gep_u = getelementptr i32, ptr addrspace(1) %gbuf, i32 %sum_u
  %g_load_u = load i32, ptr addrspace(1) %g_gep_u, align 4
  %g_gep_d = getelementptr i32, ptr addrspace(1) %gbuf, i32 %lane
  %g_load_d = load i32, ptr addrspace(1) %g_gep_d, align 4
  %g_vol = load volatile i32, ptr addrspace(1) %g_gep_u, align 4
  %g_atom = load atomic i32, ptr addrspace(1) %g_gep_u monotonic, align 4
  %c_load = load i32, ptr addrspace(2) %cbuf, align 4
  %l_load = load i32, ptr addrspace(3) @local_arr, align 4
  %p_load = load i32, ptr %priv, align 4
  %gen_load = load i32, ptr addrspace(4) %genbuf, align 4
  %add_undef = add i32 %n, undef
  %add_poison = add i32 %n, poison
  %frz_undef = freeze i32 undef
  %frz_poison = freeze i32 poison
  %frz_u = freeze i32 %sum_u
  ret void
}

; Non-kernel function arguments are conservatively divergent, while uniform
; builtins remain uniform.
; CHECK-LABEL: SubgroupUniformityInfo for function 'non_kernel_args':
; CHECK: Arguments:
; CHECK-NEXT: [DIVERGENT] i32 %x
; CHECK: [DIVERGENT]  %inc = add i32 %x, 1
; CHECK: [UNIFORM]  %gid = call spir_func i32 @_Z12get_group_idj(i32 0)
define spir_func i32 @non_kernel_args(i32 %x) {
entry:
  %inc = add i32 %x, 1
  %gid = call spir_func i32 @_Z12get_group_idj(i32 0)
  %res = add i32 %inc, %gid
  ret i32 %res
}
