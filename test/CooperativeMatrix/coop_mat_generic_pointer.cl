// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// Generic pointers under -cl-std=CL2.0 must lower to the real address space
// before reaching the cooperative matrix load/store.

// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[wg:%[^ ]+]] = OpTypePointer Workgroup [[float]]
// CHECK-DAG: [[sb:%[^ ]+]] = OpTypePointer StorageBuffer [[float]]
// CHECK: [[wgptr:%[0-9]+]] = OpAccessChain [[wg]] {{%[0-9]+}} %uint_0
// CHECK: [[sbptr:%[0-9]+]] = OpAccessChain [[sb]] {{%[0-9]+}} %uint_0 %uint_0
// CHECK: OpCooperativeMatrixLoadKHR {{%[0-9]+}} [[sbptr]] %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4
// CHECK: OpCooperativeMatrixLoadKHR {{%[0-9]+}} [[wgptr]] %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4
// CHECK: OpCooperativeMatrixStoreKHR [[sbptr]] {{%[0-9]+}} %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void generic_pointer(global float *out, local float *tile) {
  float *gp = out;
  float *lp = tile;
  mat_acc_t m;
  m = coop_mat_load(gp, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  m = coop_mat_load(lp, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  coop_mat_store(gp, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
