// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -cl-uniform-work-group-size -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -untyped-pointers -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// Verifies portable cooperative matrix Workgroup scratch lowering under
// -untyped-pointers alongside a user __local kernel argument:
// 1. Both Workgroup OpUntypedVariableKHR variables are Block-decorated
//    structs without Aliased (valid and non-aliasing under
//    SPV_KHR_untyped_pointers).
// 2. OpCooperativeMatrixLoadKHR and OpCooperativeMatrixStoreKHR use byte
//    strides (32 bytes for 8x16/16x16 f16, 64 bytes for 8x16 f32) on
//    untyped Workgroup pointers from OpUntypedAccessChainKHR.

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-DAG: OpCapability UntypedPointers
// CHECK-DAG: OpCapability WorkgroupMemoryExplicitLayoutKHR
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"
// CHECK-DAG: OpExtension "SPV_KHR_untyped_pointers"
// CHECK-DAG: OpExtension "SPV_KHR_workgroup_memory_explicit_layout"
// CHECK: OpMemoryModel Logical Vulkan
// CHECK-NOT: OpDecorate {{.*}} Aliased
// CHECK: OpDecorate {{%[a-zA-Z0-9_]+}} ArrayStride 16
// CHECK-NOT: OpDecorate {{.*}} Aliased
// CHECK: OpDecorate {{%[a-zA-Z0-9_]+}} ArrayStride 512
// CHECK-NOT: OpDecorate {{.*}} Aliased
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_0:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 0{{$}}
// CHECK-DAG: [[uint_1:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 1{{$}}
// CHECK-DAG: [[uint_32:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 32{{$}}
// CHECK-DAG: [[uint_64:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 64{{$}}
// CHECK-DAG: [[ptr_wg:%[a-zA-Z0-9_]+]] = OpTypeUntypedPointerKHR Workgroup
// CHECK: OpUntypedVariableKHR [[ptr_wg]] Workgroup
// CHECK: OpUntypedVariableKHR [[ptr_wg]] Workgroup
// CHECK: OpFunction
// CHECK: OpUntypedAccessChainKHR [[ptr_wg]]
// CHECK: OpCooperativeMatrixLoadKHR {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}} [[uint_0]] [[uint_32]]
// CHECK: OpCooperativeMatrixLoadKHR {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}} [[uint_1]] [[uint_32]]
// CHECK: OpCooperativeMatrixMulAddKHR
// CHECK: OpCooperativeMatrixStoreKHR {{%[a-zA-Z0-9_]+}} {{%[a-zA-Z0-9_]+}} [[uint_0]] [[uint_64]]
// CHECK: OpFunctionEnd

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_untyped_scratch_with_local(global const ushort *A,
                                            global const int8 *B,
                                            local int *tmp,
                                            global float *out) {
  uint lid = get_sub_group_local_id();
  tmp[lid] = (int)lid;
  barrier(CLK_LOCAL_MEM_FENCE);
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 c = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = c.s0 + (float)tmp[lid ^ 1u];
}
