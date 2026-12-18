// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// OpIMul is sign-agnostic and OpSNegate only requires an integer component
// type, so both validate against the unsigned component type.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[int:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[subgroup:%[^ ]+]] = OpConstant [[int]] 3
// CHECK-DAG: [[dim:%[^ ]+]] = OpConstant [[int]] 16
// CHECK-DAG: [[iacc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[int]] [[subgroup]] [[dim]] [[dim]] {{%[^ ]+}}

// CHECK: OpCompositeConstruct [[iacc_ty]]
// CHECK: OpIMul [[iacc_ty]]
// CHECK: OpSNegate [[iacc_ty]]

typedef int __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                    CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_int_t;

kernel void scale_and_negate(global int *src_buf, global int *dst_buf, int factor_val) {
  mat_int_t mat;
  mat_int_t scaled;
  mat_int_t negated;

  mat = coop_mat_load(src_buf, mat, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  scaled = mat * factor_val;
  negated = -scaled;

  coop_mat_store(dst_buf, negated, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
