// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -int8 -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"
// CHECK-DAG: [[i8:%[^ ]+]] = OpTypeInt 8 0
// CHECK-DAG: [[i32:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: OpTypeCooperativeMatrixKHR [[i8]]
// CHECK-DAG: [[acc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[i32]]
// CHECK: OpCooperativeMatrixMulAddKHR [[acc_ty]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{.*}}MatrixASignedComponentsKHR{{.*}}MatrixBSignedComponentsKHR{{.*}}MatrixCSignedComponentsKHR{{.*}}MatrixResultSignedComponentsKHR{{.*}}

#define TILE_M 16
#define TILE_N 16
#define TILE_K 16

typedef char
    __attribute__((coop_mat(memory_scope_sub_group, TILE_M,
                            TILE_K, CLK_COOPERATIVE_MATRIX_A))) mat_a_t;
typedef char
    __attribute__((coop_mat(memory_scope_sub_group, TILE_K,
                            TILE_N, CLK_COOPERATIVE_MATRIX_B))) mat_b_t;
typedef int __attribute__((
    coop_mat(memory_scope_sub_group, TILE_M, TILE_N,
             CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void matmul_i8(global char *a_buf, global char *b_buf,
                      global int *out_buf, const uint a_stride,
                      const uint b_stride, const uint out_stride) {
  mat_a_t a;
  mat_b_t b;
  mat_acc_t c;

  c = coop_mat_init(c, 0);

  a = coop_mat_load(a_buf, a, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, a_stride);
  b = coop_mat_load(b_buf, b, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, b_stride);

  // Signedness is declared only via the operands bitmask.
  c = coop_mat_mulAdd(a, b, c,
                      CLK_COOPERATIVE_MATRIX_OPERAND_MATRIX_A_SIGNED |
                          CLK_COOPERATIVE_MATRIX_OPERAND_MATRIX_B_SIGNED |
                          CLK_COOPERATIVE_MATRIX_OPERAND_MATRIX_C_SIGNED |
                          CLK_COOPERATIVE_MATRIX_OPERAND_MATRIX_RESULT_SIGNED);

  coop_mat_store(out_buf, c, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR,
                 out_stride);
}
