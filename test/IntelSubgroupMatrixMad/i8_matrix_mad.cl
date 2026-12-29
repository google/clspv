// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-DAG: OpCapability Int8
// CHECK-DAG: OpCapability GroupNonUniform
// CHECK-DAG: OpCapability GroupNonUniformShuffle
// CHECK-DAG: OpCapability VulkanMemoryModel
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[uchar:%[a-zA-Z0-9_]+]] = OpTypeInt 8 0
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_0:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 0{{$}}
// CHECK-DAG: [[uint_1:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 1{{$}}
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// CHECK-DAG: [[uint_32:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 32{{$}}
// CHECK-DAG: [[matA:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[uchar]] [[uint_3]] [[uint_8]] [[uint_32]] [[uint_0]]
// CHECK-DAG: [[matB:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[uchar]] [[uint_3]] [[uint_32]] [[uint_16]] [[uint_1]]
// CHECK-DAG: [[matC:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[uint]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK: OpFunction
// CHECK-NOT: OpCompositeInsert [[matA]]
// CHECK-NOT: OpCompositeInsert [[matB]]
// CHECK-NOT: OpCompositeInsert [[matC]]
// CHECK: OpCooperativeMatrixLoadKHR [[matA]]
// CHECK: OpCooperativeMatrixLoadKHR [[matB]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]] {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}} MatrixASignedComponentsKHR|MatrixBSignedComponentsKHR|MatrixCSignedComponentsKHR|MatrixResultSignedComponentsKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matC]] {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}}{{$}}
// CHECK: OpCooperativeMatrixStoreKHR

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

kernel void test_i8_mad(global const ushort *A,
                        global const int8 *Bs,
                        global const uint8 *Bu,
                        global int *out) {
  uint lid = get_sub_group_local_id();
  ushort8 au = intel_sub_group_block_read_us8(A);
  short8 as_v = as_short8(au);
  int8 bs = Bs[lid];
  uint8 bu = Bu[lid];

  int8 c0 = intel_sub_group_i8_i8_matrix_mad_k32(as_v, bs, (int8)(0));
  int8 c1 = intel_sub_group_u8_u8_matrix_mad_k32(au, bu, c0);

  out[0 * 16 + lid] = c1.s0;
  out[1 * 16 + lid] = c1.s1;
  out[2 * 16 + lid] = c1.s2;
  out[3 * 16 + lid] = c1.s3;
  out[4 * 16 + lid] = c1.s4;
  out[5 * 16 + lid] = c1.s5;
  out[6 * 16 + lid] = c1.s6;
  out[7 * 16 + lid] = c1.s7;
}
