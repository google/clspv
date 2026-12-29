// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// The component type is the module's shared unsigned OpTypeInt; signedness
// is carried by the opcodes: OpSDiv for `int`, OpUDiv for `uint`.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[int:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[subgroup:%[^ ]+]] = OpConstant [[int]] 3
// CHECK-DAG: [[dim:%[^ ]+]] = OpConstant [[int]] 16

// CHECK-DAG: [[iacc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[int]] [[subgroup]] [[dim]] [[dim]] {{%[^ ]+}}

// CHECK: OpIAdd [[iacc_ty]]
// CHECK: OpISub [[iacc_ty]]
// CHECK: OpIMul [[iacc_ty]]
// CHECK: OpSDiv [[iacc_ty]]
// CHECK: OpUDiv [[iacc_ty]]

typedef int __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                    CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_int_t;
typedef uint __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                     CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_uint_t;

kernel void int_elementwise(global int *lhs_buf, global int *rhs_buf,
                            global int *dst_buf) {
  mat_int_t lhs;
  mat_int_t rhs;
  mat_int_t res;

  lhs = coop_mat_load(lhs_buf, lhs, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  rhs = coop_mat_load(rhs_buf, rhs, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);

  res = lhs + rhs;
  res = res - rhs;
  res = res * rhs;
  res = res / rhs;

  coop_mat_store(dst_buf, res, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}

kernel void uint_elementwise(global uint *lhs_buf, global uint *rhs_buf,
                             global uint *dst_buf) {
  mat_uint_t lhs;
  mat_uint_t rhs;
  mat_uint_t res;

  lhs = coop_mat_load(lhs_buf, lhs, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  rhs = coop_mat_load(rhs_buf, rhs, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);

  res = lhs / rhs;

  coop_mat_store(dst_buf, res, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
