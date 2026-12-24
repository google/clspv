; RUN: clspv-opt %s --passes=lower-intel-subgroup-matrix -o %t.ll
; RUN: FileCheck %s < %t.ll

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

declare spir_func i32 @_Z22get_sub_group_local_idv()
declare spir_func <8 x half> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv8_sDv8_iDv8_Dh(<8 x i16>, <8 x i32>, <8 x half>)
declare spir_func <4 x float> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv4_sDv8_iDv4_f(<4 x i16>, <8 x i32>, <4 x float>)
declare spir_func <8 x float> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv8_sDv8_iDv8_f(<8 x i16>, <8 x i32>, <8 x float>)

; When a dominated block (%use_bb) precedes its dominating block (%def_bb) in
; the function block list, dominance-order traversal still lowers %def_bb first
; so the half8 accumulator chains directly in FP32 without an intermediate
; store/reload or FP16 truncation.
; CHECK-LABEL: define spir_kernel void @reordered_blocks_half8_chain(
; CHECK-NOT: @clspv.coopmat_load_c_f32
; CHECK: use_bb:
; CHECK-NOT: @clspv.coopmat_load_c_f32
; CHECK: call spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @clspv.coopmat_muladd_f16({{.*}}, target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) [[DEF_MAT:%[a-zA-Z0-9_.]+]])
; CHECK: call spir_func { <4 x float>, <4 x float> } @clspv.coopmat_store_f32
; CHECK: ret void
; CHECK: def_bb:
; CHECK-NOT: @clspv.coopmat_store_f32
; CHECK-NOT: fptrunc
; CHECK: [[DEF_MAT]] = call spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @clspv.coopmat_muladd_f16(
; CHECK-NOT: @clspv.coopmat_store_f32
; CHECK: br label %use_bb
define spir_kernel void @reordered_blocks_half8_chain(<8 x i16> %a0, <8 x i16> %a1, <8 x i32> %b0, <8 x i32> %b1, ptr addrspace(1) %out) {
entry:
  br label %def_bb

use_bb:
  %c1 = call spir_func <8 x half> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv8_sDv8_iDv8_Dh(<8 x i16> %a1, <8 x i32> %b1, <8 x half> %c0)
  store <8 x half> %c1, ptr addrspace(1) %out, align 16
  ret void

def_bb:
  %c0 = call spir_func <8 x half> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv8_sDv8_iDv8_Dh(<8 x i16> %a0, <8 x i32> %b0, <8 x half> zeroinitializer)
  br label %use_bb
}

; When %use_bb precedes %def_bb in the block list, two short4 calls in %use_bb
; sharing Matrix B still pair into a single muladd even when the second call's
; accumulator comes from %def_bb.
; CHECK-LABEL: define spir_kernel void @reordered_blocks_short4_pair(
; CHECK: use_bb:
; CHECK: call spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @clspv.coopmat_muladd_f16
; CHECK-NOT: @clspv.coopmat_muladd_f16
; CHECK: ret void
; CHECK: def_bb:
; CHECK: call spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @clspv.coopmat_muladd_f16
; CHECK: br label %use_bb
define spir_kernel void @reordered_blocks_short4_pair(<4 x i16> %s0, <4 x i16> %s1, <8 x i32> %b0, <8 x i32> %b1, ptr addrspace(1) %out0, ptr addrspace(1) %out1) {
entry:
  br label %def_bb

use_bb:
  %p0 = call spir_func <4 x float> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv4_sDv8_iDv4_f(<4 x i16> %s0, <8 x i32> %b1, <4 x float> zeroinitializer)
  %p1 = call spir_func <4 x float> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv4_sDv8_iDv4_f(<4 x i16> %s1, <8 x i32> %b1, <4 x float> %d0)
  store <4 x float> %p0, ptr addrspace(1) %out0, align 16
  store <4 x float> %p1, ptr addrspace(1) %out1, align 16
  ret void

def_bb:
  %d0 = call spir_func <4 x float> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv4_sDv8_iDv4_f(<4 x i16> %s0, <8 x i32> %b0, <4 x float> zeroinitializer)
  br label %use_bb
}

; On spirv32, a peeled constant offset (600000000) scaled by 4 for scalar i32
; flattening (2400000000) overflows signed i32. Flattening must bail out
; cleanly to the non-flattened clone path instead of asserting in
; ConstantInt::getSigned.
; CHECK-LABEL: define spir_kernel void @spirv32_flattened_gep_const_overflow(
; CHECK: getelementptr <8 x i16>, ptr addrspace(1) %base_i32
; CHECK: getelementptr <8 x i16>, ptr addrspace(1) %base_i32
; CHECK: load <4 x i32>, ptr addrspace(1)
; CHECK: load <4 x i32>, ptr addrspace(1)
; CHECK: call spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @clspv.coopmat_muladd_f16
; CHECK: ret void
define spir_kernel void @spirv32_flattened_gep_const_overflow(ptr addrspace(1) noalias %A, ptr addrspace(1) %out, <8 x i32> %b, i32 %u) {
entry:
  %lid = call spir_func i32 @_Z22get_sub_group_local_idv()
  %base_i32 = getelementptr inbounds i32, ptr addrspace(1) %A, i32 %u
  %idx = add i32 %lid, 600000000
  %gep = getelementptr <8 x i16>, ptr addrspace(1) %base_i32, i32 %idx
  %a = load <8 x i16>, ptr addrspace(1) %gep, align 16
  %res = call spir_func <8 x float> @_Z38intel_sub_group_f16_f16_matrix_mad_k16Dv8_sDv8_iDv8_f(<8 x i16> %a, <8 x i32> %b, <8 x float> zeroinitializer)
  store <8 x float> %res, ptr addrspace(1) %out, align 32
  ret void
}
