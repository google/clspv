// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -cl-uniform-work-group-size -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// Verifies that Matrix A loads with divergent addresses (non-uniform
// local_id(1), a PHI merging constants from divergent branches, or
// global_id(0)) lower cleanly through portable Workgroup scratch staging and
// OpCooperativeMatrixLoadKHR/StoreKHR without cross-lane reads on user memory.

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-DAG: OpCapability GroupNonUniformShuffle
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK: OpFunction
// CHECK: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunction
// CHECK: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunction
// CHECK: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR
// CHECK: OpCooperativeMatrixStoreKHR

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

__attribute__((reqd_work_group_size(8, 2, 1)))
kernel void test_divergent_local_id_y(local const short8 *tileA,
                                      global const int8 *B,
                                      global float *out) {
  uint lid = get_sub_group_local_id();
  uint ly = get_local_id(1);
  short8 a = tileA[ly * 16 + lid];
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = acc.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_divergent_phi_offset(global const short8 *tileA,
                                      global const int8 *B,
                                      global float *out,
                                      int flag) {
  uint lid = get_sub_group_local_id();
  uint off = 0;
  if ((lid < 8) && (flag != 0)) {
    off = 16;
  } else {
    off = 32;
  }
  short8 a = tileA[off + lid];
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = acc.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_divergent_global_id_x(global const short8 *tileA,
                                       global const int8 *B,
                                       global float *out) {
  uint lid = get_sub_group_local_id();
  uint gx = get_global_id(0);
  short8 a = tileA[gx * 16 + lid];
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = acc.s0;
}
