// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// Non-zero constant and dynamic integer fills.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[int:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[iacc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[int]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}

// CHECK-DAG: OpConstantComposite [[iacc_ty]]{{.*}}
// CHECK-DAG: OpCompositeConstruct [[iacc_ty]]{{.*}}

typedef int __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                    CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_int_t;

kernel void int_fill(global int *dst_buf, int seed_val) {
  mat_int_t constant_fill;
  mat_int_t dynamic_fill;

  constant_fill = coop_mat_init(constant_fill, 3);
  dynamic_fill = coop_mat_init(dynamic_fill, seed_val);

  coop_mat_store(dst_buf, constant_fill, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  coop_mat_store(dst_buf + 256, dynamic_fill, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
