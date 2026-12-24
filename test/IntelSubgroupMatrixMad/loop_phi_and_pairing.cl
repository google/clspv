// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// Verifies:
// 1. Cooperative matrix PHI promotion works when the loop accumulator is
//    seeded by a zero-accumulator matrix_mad call before the loop.
// 2. Pairing short4 calls that share Matrix B while an intervening call uses
//    the same Matrix A produces valid dominating SSA values.
// 3. Paired short4 calls with matching loop accumulator PHIs promote to a
//    single shared cooperative matrix OpPhi without dead vector PHIs.
// 4. Loop bounds computed with pure OpenCL builtins (min/max) remain
//    subgroup-uniform and promote loop accumulator PHIs.
// 5. Loop pointer PHIs on Matrix A loads lower to integer index PHIs (avoiding
//    VariablePointers) and hoist non-uniform loop-invariant base shuffles out
//    of the inner loop.

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-NOT: OpCapability VariablePointers
// CHECK-NOT: OpTypeInt 8
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[v4float:%[a-zA-Z0-9_]+]] = OpTypeVector [[float]] 4
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// CHECK-DAG: [[matC:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[float]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK: OpFunction
// CHECK: OpPhi [[matC]]
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd
// CHECK: OpFunction
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd
// CHECK: OpFunction
// CHECK-NOT: OpPhi [[v4float]]
// CHECK: OpPhi [[matC]]
// CHECK-NOT: OpPhi [[v4float]]
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd
// CHECK: OpFunction
// CHECK: OpPhi [[matC]]
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd
// CHECK: OpFunction
// CHECK: OpGroupNonUniformShuffle
// CHECK: OpPhi [[matC]]
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpLoopMerge
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

kernel void test_seeded_loop_phi(global const ushort *A,
                                 global const int8 *B,
                                 global float *out,
                                 int K) {
  uint lid = get_sub_group_local_id();
  short8 a0 = as_short8(intel_sub_group_block_read_us8(A));
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a0, B[lid], (float8)(0.0f));
  for (int k = 1; k < K; ++k) {
    short8 ak = as_short8(intel_sub_group_block_read_us8(A + k * 128));
    acc = intel_sub_group_f16_f16_matrix_mad_k16(ak, B[k * 16 + lid], acc);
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

kernel void test_short4_pairing_dominance(global const ushort *A0,
                                          global const ushort *A1,
                                          global const int8 *B0,
                                          global const int8 *B1,
                                          global float *out) {
  uint lid = get_sub_group_local_id();
  short4 a0 = (short4)((short)A0[lid], (short)A0[32 + lid],
                       (short)A0[64 + lid], (short)A0[96 + lid]);
  short4 a1 = (short4)((short)A1[lid], (short)A1[32 + lid],
                       (short)A1[64 + lid], (short)A1[96 + lid]);
  int8 b0 = B0[lid];
  int8 b1 = B1[lid];

  // Call 0 pairs with Call 2 (shared b0) while Call 1 uses the same a1.
  float4 r0 = intel_sub_group_f16_f16_matrix_mad_k16(a0, b0, (float4)(0.0f));
  float4 r1 = intel_sub_group_f16_f16_matrix_mad_k16(a1, b1, (float4)(0.0f));
  float4 r2 = intel_sub_group_f16_f16_matrix_mad_k16(a1, b0, (float4)(0.0f));
  float4 sum = r0 + r1 + r2;
  out[0 * 16 + lid] = sum.x;
  out[1 * 16 + lid] = sum.y;
  out[2 * 16 + lid] = sum.z;
  out[3 * 16 + lid] = sum.w;
}

kernel void test_paired_short4_dual_phi(global const ushort *A0,
                                        global const ushort *A1,
                                        global const int8 *B,
                                        global float *out0,
                                        global float *out1,
                                        int K) {
  uint lid = get_sub_group_local_id();
  float4 acc0 = (float4)(0.0f);
  float4 acc1 = (float4)(0.0f);
  for (int k = 0; k < K; ++k) {
    short4 a0 = as_short4(intel_sub_group_block_read_us4(A0 + k * 64));
    short4 a1 = as_short4(intel_sub_group_block_read_us4(A1 + k * 64));
    int8 b = B[k * 16 + lid];
    acc0 = intel_sub_group_f16_f16_matrix_mad_k16(a0, b, acc0);
    acc1 = intel_sub_group_f16_f16_matrix_mad_k16(a1, b, acc1);
  }
  out0[0 * 16 + lid] = acc0.x;
  out0[1 * 16 + lid] = acc0.y;
  out0[2 * 16 + lid] = acc0.z;
  out0[3 * 16 + lid] = acc0.w;
  out1[0 * 16 + lid] = acc1.x;
  out1[1 * 16 + lid] = acc1.y;
  out1[2 * 16 + lid] = acc1.z;
  out1[3 * 16 + lid] = acc1.w;
}

kernel void test_min_loop_bound_and_ptr_phi(global const uint2 *restrict weights,
                                            global const int8 *B,
                                            global const int *params,
                                            global float *out0,
                                            global float *out1,
                                            int max_k) {
  uint lid = get_sub_group_local_id();
  int k_end = min(params[0], max_k);
  global const uint2 *wptr = weights + get_group_id(0) * max_k * 32;
  float4 acc0 = (float4)(0.0f);
  float4 acc1 = (float4)(0.0f);
  for (int k = 0; k < k_end; ++k) {
    short4 w0 = ((global const short4 *)wptr)[lid];
    short4 w1 = ((global const short4 *)wptr)[lid + 16];
    wptr += 32;
    int8 b = B[k * 16 + lid];
    acc0 = intel_sub_group_f16_f16_matrix_mad_k16(w0, b, acc0);
    acc1 = intel_sub_group_f16_f16_matrix_mad_k16(w1, b, acc1);
  }
  out0[lid] = acc0.x;
  out1[lid] = acc1.x;
}

kernel void test_hoisted_nonuniform_base_ptr_phi(global const uint *restrict weights,
                                                 global const int8 *B,
                                                 global float *out0,
                                                 global float *out1,
                                                 int K) {
  uint lid = get_sub_group_local_id();
  global const uint *wptr = weights + get_global_id(1) * K * 64;
  float4 acc0 = (float4)(0.0f);
  float4 acc1 = (float4)(0.0f);
  for (int k = 0; k < K; ++k) {
    short4 w0 = ((global const short4 *)wptr)[lid];
    short4 w1 = ((global const short4 *)wptr)[lid + 16];
    wptr += 64;
    int8 b = B[k * 16 + lid];
    acc0 = intel_sub_group_f16_f16_matrix_mad_k16(w0, b, acc0);
    acc1 = intel_sub_group_f16_f16_matrix_mad_k16(w1, b, acc1);
  }
  out0[lid] = acc0.x;
  out1[lid] = acc1.x;
}
