// Cooperative matrices require the Vulkan memory model because the
// CooperativeMatrixKHR capability depends on VulkanMemoryModel.

// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv --spv-version=1.6 2>&1 | FileCheck %s --check-prefix=ERR
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// ERR: error: cooperative matrix requires the Vulkan memory model; re-run with -vulkan-memory-model
// ERR-NOT: error: cooperative matrix requires the Vulkan memory model

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void fill(global float *dst_buf) {
  mat_acc_t acc;
  acc = coop_mat_init(acc, 1.0f);
  coop_mat_store(dst_buf, acc, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
