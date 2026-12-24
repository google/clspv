// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -untyped-pointers
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// Untyped pointers take the Stride operand in bytes (SPV_KHR_untyped_pointers),
// so 16 floats of element stride become a 64-byte stride.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_untyped_pointers"

// CHECK-DAG: [[uint:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[facc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[float]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}

// CHECK: OpCooperativeMatrixLoadKHR [[facc_ty]] {{.*}} %uint_64
// CHECK: OpCooperativeMatrixStoreKHR {{.*}} %uint_64
// CHECK: OpIMul [[uint]] {{.*}} %uint_4

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void untyped_stride(global float *src_buf, global float *dst_buf, const uint stride_val) {
  mat_acc_t m;
  mat_acc_t n;

  m = coop_mat_load(src_buf, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  coop_mat_store(dst_buf, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);

  n = coop_mat_load(src_buf, n, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, stride_val);
  coop_mat_store(dst_buf, n, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, stride_val);
}
