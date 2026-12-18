// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// Type Definitions
// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[acc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[float]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}

// CHECK-DAG: OpConstantComposite [[acc_ty]]{{.*}}
// CHECK-DAG: OpCompositeConstruct [[acc_ty]]{{.*}}

// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpCooperativeMatrixStoreKHR

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void fill(global float *dst_buf, float seed_val) {
  mat_acc_t constant_fill;
  mat_acc_t dynamic_fill;

  constant_fill = coop_mat_init(constant_fill, 2.5f);
  dynamic_fill = coop_mat_init(dynamic_fill, seed_val);

  coop_mat_store(dst_buf, constant_fill, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  coop_mat_store(dst_buf + 256, dynamic_fill, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
