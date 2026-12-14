// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// Check cooperative matrix load/store from __local (Workgroup) memory.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// Type Definitions
// CHECK-DAG: [[uint:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[subgroup:%[^ ]+]] = OpConstant [[uint]] 3
// CHECK-DAG: [[dim:%[^ ]+]] = OpConstant [[uint]] 16

// Matrix Type
// CHECK-DAG: [[acc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[float]] [[subgroup]] [[dim]] [[dim]] {{%[^ ]+}}

// CHECK: OpCooperativeMatrixLoadKHR [[acc_ty]] {{.*}} {{MakePointerVisible[|]NonPrivatePointer}}
// CHECK: OpCooperativeMatrixStoreKHR {{.*}} {{MakePointerAvailable[|]NonPrivatePointer}}

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void local_load_store(global float *src_buf, global float *dst_buf) {
  __local float tile[256];

  mat_acc_t m;

  m = coop_mat_load(tile, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  m = m + m;
  coop_mat_store(tile, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);

  coop_mat_store(dst_buf, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
