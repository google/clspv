// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -int8 -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[uint:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[u8:%[^ ]+]] = OpTypeInt 8 0
// CHECK-DAG: [[i32:%[^ ]+]] = OpTypeInt 32 1

// CHECK-DAG: [[mat_a_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[u8]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}
// CHECK-DAG: [[acc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[i32]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}

// CHECK: OpCooperativeMatrixMulAddKHR [[acc_ty]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{.*}}MatrixCSignedComponentsKHR{{.*}}MatrixResultSignedComponentsKHR{{.*}}

// CHECK: OpCooperativeMatrixStoreKHR

typedef uchar __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_A))) mat_a_t;
typedef uchar __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_B))) mat_b_t;
typedef int __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                    CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void matmul_u8(global uchar *a_buf,
                      global uchar *b_buf,
                      global int *c_buf,
                      global int *out_buf,
                      const uint a_stride,
                      const uint b_stride,
                      const uint c_stride,
                      const uint out_stride) {
  mat_a_t a;
  mat_b_t b;
  mat_acc_t c;
  mat_acc_t d;

  c = coop_mat_load(c_buf, c, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, c_stride);
  a = coop_mat_load(a_buf, a, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, a_stride);
  b = coop_mat_load(b_buf, b, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, b_stride);

  d = coop_mat_mulAdd(a, b, c);

  coop_mat_store(out_buf, d, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, out_stride);
}
