// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[uint:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[subgroup:%[^ ]+]] = OpConstant [[uint]] 3
// CHECK-DAG: [[dim:%[^ ]+]] = OpConstant [[uint]] 16

// CHECK-DAG: [[acc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[float]] [[subgroup]] [[dim]] [[dim]] {{%[^ ]+}}

// Element wise Operations
// CHECK: OpFAdd [[acc_ty]]
// CHECK: OpFSub [[acc_ty]]
// CHECK: OpFMul [[acc_ty]]
// CHECK: OpFDiv [[acc_ty]]

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void elementwise(global float *lhs_buf, global float *rhs_buf,
                        global float *dst_buf) {
  mat_acc_t lhs;
  mat_acc_t rhs;
  mat_acc_t res;

  lhs = coop_mat_load(lhs_buf, lhs, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  rhs = coop_mat_load(rhs_buf, rhs, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);

  res = lhs + rhs;
  res = res - rhs;
  res = res * rhs;
  res = res / rhs;

  coop_mat_store(dst_buf, res, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
