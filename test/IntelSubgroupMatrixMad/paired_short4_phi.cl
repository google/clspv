// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// Regression test: when a paired short4 call carries a loop PHI in its lower 4
// rows and a zero accumulator in its upper 4 rows whose result is live, the
// single-half PHI must not be promoted to a cooperative matrix PHI (otherwise
// the upper 4 rows would carry previous iterations' results instead of zero).

// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// CHECK-DAG: [[matC:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[float]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK: OpFunction
// CHECK-NOT: OpPhi [[matC]]
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK-NOT: OpPhi [[matC]]

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

kernel void test_paired_short4_live_upper(global const ushort *A0,
                                          global const ushort *A1,
                                          global const int8 *B,
                                          global float *out_acc,
                                          global float *out_tmp,
                                          int K) {
  uint lid = get_sub_group_local_id();
  float4 acc0 = (float4)(0.0f);
  for (int k = 0; k < K; ++k) {
    short4 a0 = as_short4(intel_sub_group_block_read_us4(A0 + k * 64));
    short4 a1 = as_short4(intel_sub_group_block_read_us4(A1 + k * 64));
    int8 b = B[k * 16 + lid];
    acc0 = intel_sub_group_f16_f16_matrix_mad_k16(a0, b, acc0);
    float4 tmp = intel_sub_group_f16_f16_matrix_mad_k16(a1, b, (float4)(0.0f));
    out_tmp[k * 64 + 0 * 16 + lid] = tmp.x;
    out_tmp[k * 64 + 1 * 16 + lid] = tmp.y;
    out_tmp[k * 64 + 2 * 16 + lid] = tmp.z;
    out_tmp[k * 64 + 3 * 16 + lid] = tmp.w;
  }
  out_acc[0 * 16 + lid] = acc0.x;
  out_acc[1 * 16 + lid] = acc0.y;
  out_acc[2 * 16 + lid] = acc0.z;
  out_acc[3 * 16 + lid] = acc0.w;
}
