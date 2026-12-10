// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s --check-prefixes=CHECK,F32ACC < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -coopmat-f16-acc -o %t.f16acc.spv
// RUN: spirv-dis -o %t.f16acc.spvasm %t.f16acc.spv
// RUN: FileCheck %s --check-prefixes=CHECK,F16ACC < %t.f16acc.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.f16acc.spv

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-DAG: OpCapability Float16
// CHECK-DAG: OpCapability GroupNonUniform
// CHECK-DAG: OpCapability GroupNonUniformShuffle
// CHECK-DAG: OpCapability VulkanMemoryModel
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[half:%[a-zA-Z0-9_]+]] = OpTypeFloat 16
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_0:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 0{{$}}
// CHECK-DAG: [[uint_1:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 1{{$}}
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// CHECK-DAG: [[matA:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_0]]
// CHECK-DAG: [[matB:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_16]] [[uint_16]] [[uint_1]]
// CHECK-DAG: [[matCF32:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[float]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// F16ACC-DAG: [[matCF16:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK-DAG: OpSpecConstantOp [[uint]] ShiftRightLogical
// CHECK: OpFunction
// CHECK-NOT: OpCompositeInsert [[matA]]
// CHECK-NOT: OpCompositeInsert [[matB]]
// CHECK-NOT: OpCompositeInsert [[matCF32]]
// F16ACC-NOT: OpCompositeInsert [[matCF16]]
// F16ACC-NOT: OpFConvert [[matCF32]]
// F16ACC-NOT: OpFConvert [[matCF16]]
// CHECK: OpCooperativeMatrixLoadKHR [[matA]]
// CHECK: OpCooperativeMatrixLoadKHR [[matB]]
// F32ACC: OpCooperativeMatrixMulAddKHR [[matCF32]]
// F16ACC: OpCooperativeMatrixMulAddKHR [[matCF16]]
// CHECK: OpCooperativeMatrixStoreKHR
// F16ACC: OpCooperativeMatrixLoadKHR [[matCF16]]
// F16ACC: OpCooperativeMatrixMulAddKHR [[matCF16]]
// F16ACC-NOT: OpFConvert [[matCF32]]
// F16ACC-NOT: OpFConvert [[matCF16]]

#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable

kernel void test_f16_mad(global const ushort *A,
                         global const int8 *B0,
                         global const int8 *B1,
                         global const half *in_h,
                         global half *out_h,
                         global float *out_f) {
  uint lid = get_sub_group_local_id();
  int8 b0 = B0[lid];
  int8 b1 = B1[lid];

  // Block-read input with half8 accumulator and chaining.
  short8 a_fast = as_short8(intel_sub_group_block_read_us8(A));
  half8 d0 = intel_sub_group_f16_f16_matrix_mad_k16(a_fast, b0, (half8)(0.0h));
  half8 d1 = intel_sub_group_f16_f16_matrix_mad_k16(a_fast, b1, d0);
  half8 init_h = (half8)(in_h[0 * 16 + lid], in_h[1 * 16 + lid],
                         in_h[2 * 16 + lid], in_h[3 * 16 + lid],
                         in_h[4 * 16 + lid], in_h[5 * 16 + lid],
                         in_h[6 * 16 + lid], in_h[7 * 16 + lid]);
  half8 d2 = intel_sub_group_f16_f16_matrix_mad_k16(a_fast, b0, init_h);
  half8 d_out = d1 + d2;
  out_h[0 * 16 + lid] = d_out.s0;
  out_h[1 * 16 + lid] = d_out.s1;
  out_h[2 * 16 + lid] = d_out.s2;
  out_h[3 * 16 + lid] = d_out.s3;
  out_h[4 * 16 + lid] = d_out.s4;
  out_h[5 * 16 + lid] = d_out.s5;
  out_h[6 * 16 + lid] = d_out.s6;
  out_h[7 * 16 + lid] = d_out.s7;

  // General register input with float8, short2, and scalar short.
  short8 a_gen;
  a_gen.s0 = (short)A[0 * 32 + lid];
  a_gen.s1 = (short)A[1 * 32 + lid];
  a_gen.s2 = (short)A[2 * 32 + lid];
  a_gen.s3 = (short)A[3 * 32 + lid];
  a_gen.s4 = (short)A[4 * 32 + lid];
  a_gen.s5 = (short)A[5 * 32 + lid];
  a_gen.s6 = (short)A[6 * 32 + lid];
  a_gen.s7 = (short)A[7 * 32 + lid];
  float8 df = intel_sub_group_f16_f16_matrix_mad_k16(a_gen, b0, (float8)(0.0f));
  float s1 = intel_sub_group_f16_f16_matrix_mad_k16(a_gen.s0, b1, 0.0f);
  half2 h2 = intel_sub_group_f16_f16_matrix_mad_k16(a_gen.s01, b1, (half2)(0.0h));
  out_f[0 * 16 + lid] = df.s0 + s1 + (float)h2.x;
  out_f[1 * 16 + lid] = df.s1 + (float)h2.y;
  out_f[2 * 16 + lid] = df.s2;
  out_f[3 * 16 + lid] = df.s3;
  out_f[4 * 16 + lid] = df.s4;
  out_f[5 * 16 + lid] = df.s5;
  out_f[6 * 16 + lid] = df.s6;
  out_f[7 * 16 + lid] = df.s7;
}
