// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -coopmat-layout=packed32-row-ac-col-b -long-vector -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s --check-prefixes=CHECK,F32ACC < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -coopmat-layout=packed32-row-ac-col-b -coopmat-f16-acc -long-vector -o %t.f16acc.spv
// RUN: spirv-dis -o %t.f16acc.spvasm %t.f16acc.spv
// RUN: FileCheck %s --check-prefixes=CHECK,F16ACC < %t.f16acc.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.f16acc.spv

// Verifies direct OpCompositeInsert/OpCompositeExtract lowering under
// -coopmat-layout=packed32-row-ac-col-b with zero Workgroup scratch, zero
// OpCooperativeMatrixLoadKHR/StoreKHR, and zero subgroup barriers.

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-DAG: OpCapability Float16
// CHECK-DAG: OpCapability Int8
// CHECK-DAG: OpCapability VulkanMemoryModel
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[uchar:%[a-zA-Z0-9_]+]] = OpTypeInt 8 0
// CHECK-DAG: [[half:%[a-zA-Z0-9_]+]] = OpTypeFloat 16
// F32ACC-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_0:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 0{{$}}
// CHECK-DAG: [[uint_1:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 1{{$}}
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// CHECK-DAG: [[uint_32:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 32{{$}}
// CHECK-DAG: [[matAF16:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_0]]
// CHECK-DAG: [[matBF16:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_16]] [[uint_16]] [[uint_1]]
// F32ACC-DAG: [[matCF32:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[float]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// F16ACC-DAG: [[matCF16:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK-DAG: [[matAI8:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[uchar]] [[uint_3]] [[uint_8]] [[uint_32]] [[uint_0]]
// CHECK-DAG: [[matBI8:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[uchar]] [[uint_3]] [[uint_32]] [[uint_16]] [[uint_1]]
// CHECK-DAG: [[matCI32:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[uint]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK-NOT: OpCapability VariablePointers
// CHECK-NOT: OpSpecConstantOp
// CHECK-NOT: OpVariable {{.*}} Workgroup
// CHECK-NOT: OpCooperativeMatrixLoadKHR
// CHECK-NOT: OpCooperativeMatrixStoreKHR
// CHECK-NOT: OpControlBarrier

// CHECK: OpFunction
// CHECK: OpCompositeInsert [[matAF16]]
// CHECK: OpCompositeInsert [[matBF16]]
// F32ACC: OpCooperativeMatrixMulAddKHR [[matCF32]]
// F16ACC: OpCooperativeMatrixMulAddKHR [[matCF16]]
// F32ACC: OpCompositeExtract [[float]]
// F16ACC: OpCompositeExtract [[half]]
// F16ACC: OpGroupNonUniformShuffle
// CHECK: OpFunctionEnd

// CHECK: OpFunction
// CHECK: OpCompositeInsert [[matAI8]]
// CHECK: OpCompositeInsert [[matBI8]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matCI32]]
// CHECK: OpCompositeExtract [[uint]]
// CHECK: OpFunctionEnd

#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable

kernel void test_f16_packed32(global const half4 *weights,
                              global const int8 *B,
                              global half *out_h,
                              int K) {
  uint lid = get_sub_group_local_id();
  global const half4 *wptr = weights;
  half4 acc0 = (half4)(0.0h);
  half4 acc1 = (half4)(0.0h);
  for (int k = 0; k < K; ++k) {
    short4 w0 = as_short4(intel_sub_group_block_read_us4((global const ushort *)wptr));
    short4 w1 = as_short4(intel_sub_group_block_read_us4(((global const ushort *)wptr) + 64));
    wptr += 32;
    int8 b = B[k * 16 + lid];
    acc0 = intel_sub_group_f16_f16_matrix_mad_k16(w0, b, acc0);
    acc1 = intel_sub_group_f16_f16_matrix_mad_k16(w1, b, acc1);
  }
  out_h[0 * 16 + lid] = acc0.s0;
  out_h[1 * 16 + lid] = acc0.s1;
  out_h[2 * 16 + lid] = acc0.s2;
  out_h[3 * 16 + lid] = acc0.s3;
  out_h[4 * 16 + lid] = acc1.s0;
  out_h[5 * 16 + lid] = acc1.s1;
  out_h[6 * 16 + lid] = acc1.s2;
  out_h[7 * 16 + lid] = acc1.s3;
}

kernel void test_i8_packed32(global const ushort *A,
                             global const int8 *B,
                             global int *out_i,
                             int K) {
  uint lid = get_sub_group_local_id();
  int8 acc = (int8)(0);
  for (int k = 0; k < K; ++k) {
    short8 a = as_short8(intel_sub_group_block_read_us8(A + k * 128));
    acc = intel_sub_group_i8_i8_matrix_mad_k32(a, B[k * 16 + lid], acc);
  }
  out_i[0 * 16 + lid] = acc.s0;
  out_i[1 * 16 + lid] = acc.s1;
  out_i[2 * 16 + lid] = acc.s2;
  out_i[3 * 16 + lid] = acc.s3;
  out_i[4 * 16 + lid] = acc.s4;
  out_i[5 * 16 + lid] = acc.s5;
  out_i[6 * 16 + lid] = acc.s6;
  out_i[7 * 16 + lid] = acc.s7;
}
