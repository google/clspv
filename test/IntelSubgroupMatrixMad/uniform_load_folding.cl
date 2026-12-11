// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -cl-uniform-work-group-size -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.portable.spv
// RUN: spirv-dis -o %t.portable.spvasm %t.portable.spv
// RUN: FileCheck %s --check-prefixes=CHECK,PORTABLE < %t.portable.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.portable.spv
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -cl-uniform-work-group-size -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -coopmat-layout=packed32-row-ac-col-b -long-vector -o %t.packed32.spv
// RUN: spirv-dis -o %t.packed32.spvasm %t.packed32.spv
// RUN: FileCheck %s --check-prefixes=CHECK,PACKED32 < %t.packed32.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.packed32.spv

// Verifies:
// 1. Per-size static Workgroup scratch sizing (4 subgroups = 2048 bytes for
//    reqd_work_group_size(16, 4, 1) and 1 subgroup = 512 bytes for
//    reqd_work_group_size(16, 1, 1)) in portable mode.
// 2. Shuffle-free direct C0/C1 folding of subgroup-uniform-base Matrix A loads
//    using get_sub_group_id() and size-1 Z dimension (get_local_id(2)) in both
//    portable and packed32-row-ac-col-b modes.
// 3. Layout-scoped uniformity and WAR aliasing behavior:
//    - get_local_id(1) with reqd_work_group_size(16, 4, 1) (Y > 1) and
//      non-restrict distinct __global buffers fall back to shuffles in portable
//      mode, while folding shuffle-free in packed32-row-ac-col-b mode.

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// PACKED32-NOT: OpCapability GroupNonUniformShuffle
// CHECK-DAG: OpEntryPoint GLCompute [[fn_sgid:%[a-zA-Z0-9_]+]] "test_uniform_local_load_fold"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_lid_y:%[a-zA-Z0-9_]+]] "test_local_id_y_layout_scoped"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_global_no_restrict:%[a-zA-Z0-9_]+]] "test_global_non_restrict_layout_scoped"
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// PORTABLE-DAG: [[uint_512:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 512{{$}}
// PORTABLE-DAG: [[uint_2048:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2048{{$}}
// CHECK-DAG: [[matC:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[float]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK-NOT: OpSpecConstantOp

// CHECK: [[fn_sgid]] = OpFunction
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpPhi [[matC]]
// CHECK-NOT: OpGroupNonUniformShuffle
// PORTABLE: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// PORTABLE: OpCooperativeMatrixStoreKHR
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpFunctionEnd

// CHECK: [[fn_lid_y]] = OpFunction
// PACKED32-NOT: OpGroupNonUniformShuffle
// CHECK: OpPhi [[matC]]
// PORTABLE: OpGroupNonUniformShuffle
// PACKED32-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// PACKED32-NOT: OpGroupNonUniformShuffle
// CHECK: OpFunctionEnd

// CHECK: [[fn_global_no_restrict]] = OpFunction
// PACKED32-NOT: OpGroupNonUniformShuffle
// CHECK: OpPhi [[matC]]
// PORTABLE: OpGroupNonUniformShuffle
// PACKED32-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// PACKED32-NOT: OpGroupNonUniformShuffle
// CHECK: OpFunctionEnd

// PORTABLE-DAG: OpExtInst {{.*}} WorkgroupVariableSize {{.*}} [[uint_2048]]
// PORTABLE-DAG: OpExtInst {{.*}} WorkgroupVariableSize {{.*}} [[uint_512]]

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

__attribute__((reqd_work_group_size(16, 4, 1)))
kernel void test_uniform_local_load_fold(local const short8 *tileA,
                                         global const int8 *B,
                                         global float *out,
                                         int K) {
  uint lid = get_sub_group_local_id();
  uint row_grp = get_sub_group_id() + get_group_id(1) + get_local_id(2);
  float8 acc = (float8)(0.0f);
  for (int k = 0; k < K; ++k) {
    short8 a = tileA[(row_grp * K + k) * 16 + lid];
    acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[k * 16 + lid], acc);
  }
  out[0 * 16 + lid] = acc.s0;
  out[1 * 16 + lid] = acc.s1;
  out[2 * 16 + lid] = acc.s2;
  out[3 * 16 + lid] = acc.s3;
  out[4 * 16 + lid] = acc.s4;
  out[5 * 16 + lid] = acc.s5;
  out[6 * 16 + lid] = acc.s6;
  out[7 * 16 + lid] = acc.s7;
}

__attribute__((reqd_work_group_size(16, 4, 1)))
kernel void test_local_id_y_layout_scoped(local const short8 *tileA,
                                          global const int8 *B,
                                          global float *out,
                                          int K) {
  uint lid = get_sub_group_local_id();
  uint row_grp = get_local_id(1) + get_group_id(1);
  float8 acc = (float8)(0.0f);
  for (int k = 0; k < K; ++k) {
    short8 a = tileA[(row_grp * K + k) * 16 + lid];
    acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[k * 16 + lid], acc);
  }
  out[lid] = acc.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_global_non_restrict_layout_scoped(global const short8 *A,
                                                   global const int8 *B,
                                                   global float *out,
                                                   int K) {
  uint lid = get_sub_group_local_id();
  float8 acc = (float8)(0.0f);
  for (int k = 0; k < K; ++k) {
    short8 a = A[k * 16 + lid];
    acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[k * 16 + lid], acc);
  }
  out[lid] = acc.s0;
}
