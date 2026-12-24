// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm --check-prefix=TYPED

// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -untyped-pointers
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm --check-prefix=UNTYPED

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// Stride is in units of the buffer element type, which can differ from the
// matrix component type (cl_khr_cooperative_matrix gentype). A float4 tile
// with stride 4 means 4 float4s: forwarded as-is for typed pointers
// (SPV_KHR_cooperative_matrix) and as 64 bytes for untyped pointers
// (SPV_KHR_untyped_pointers). The buffer type must be recovered from the
// allocation or the kernel argument, not from the matrix component type.

// TYPED-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// TYPED-DAG: [[v4float:%[^ ]+]] = OpTypeVector [[float]] 4
// TYPED-DAG: [[ptr:%[^ ]+]] = OpTypePointer Workgroup [[v4float]]
// TYPED-DAG: [[uchar:%[^ ]+]] = OpTypeInt 8 0
// TYPED: OpCooperativeMatrixLoadKHR {{.*}} %uint_4
// TYPED: OpCooperativeMatrixStoreKHR {{.*}} %uint_4
// TYPED: OpCooperativeMatrixLoadKHR {{.*}} %uint_4
// TYPED: OpCooperativeMatrixStoreKHR {{.*}} %uint_4
// TYPED: OpCooperativeMatrixLoadKHR {{.*}} %uint_64
// TYPED: OpCooperativeMatrixStoreKHR {{.*}} %uint_64

// UNTYPED-DAG: OpExtension "SPV_KHR_untyped_pointers"
// UNTYPED-DAG: OpTypeUntypedPointerKHR Workgroup
// UNTYPED: OpCooperativeMatrixLoadKHR {{.*}} %uint_64
// UNTYPED: OpCooperativeMatrixStoreKHR {{.*}} %uint_64
// UNTYPED: OpCooperativeMatrixLoadKHR {{.*}} %uint_64
// UNTYPED: OpCooperativeMatrixStoreKHR {{.*}} %uint_64
// UNTYPED: OpCooperativeMatrixLoadKHR {{.*}} %uint_64
// UNTYPED: OpCooperativeMatrixStoreKHR {{.*}} %uint_64

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void local_tile(global float *out) {
  __local float4 tile[64];
  mat_acc_t m;
  m = coop_mat_load(tile, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 4);
  coop_mat_store(tile, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 4);
}

kernel void global_float4(global float4 *src, global float4 *dst) {
  mat_acc_t m;
  m = coop_mat_load(src, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 4);
  coop_mat_store(dst, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 4);
}

kernel void char_buffer(global char *src, global char *dst) {
  mat_acc_t m;
  m = coop_mat_load(src, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 64);
  coop_mat_store(dst, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 64);
}
