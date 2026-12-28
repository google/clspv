// Cases that Clang currently accepts but clspv must reject with a clean
// diagnostic instead of crashing or emitting invalid SPIR-V.

// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DPRIVATE_PTR 2>&1 | FileCheck %s --check-prefix=PTR
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DCONSTANT_LOAD 2>&1 | FileCheck %s --check-prefix=PTR
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DCONSTANT_STORE 2>&1 | FileCheck %s --check-prefix=PTR
// RUN: not clspv %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -arch=spirv64 -physical-storage-buffers -DCONSTANT_LOAD 2>&1 | FileCheck %s --check-prefix=PTR
// RUN: not clspv %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -arch=spirv64 -physical-storage-buffers -DCONSTANT_STORE 2>&1 | FileCheck %s --check-prefix=PTR
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DINIT_MISMATCH 2>&1 | FileCheck %s --check-prefix=INIT
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DINIT_MATRIX_MISMATCH 2>&1 | FileCheck %s --check-prefix=INIT
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DMULADD_MASK 2>&1 | FileCheck %s --check-prefix=MASK
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DMULADD_MASK_BITS 2>&1 | FileCheck %s --check-prefix=BITS
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -DMULADD_SIGNED_FLOAT 2>&1 | FileCheck %s --check-prefix=SIGNED
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6 -int8=0 -DINT8_MATRIX 2>&1 | FileCheck %s --check-prefix=I8

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// PTR: error: coop_mat_load/store requires a pointer in the global or local address space
// INIT: error: coop_mat_init requires a {{scalar matching the matrix component type|source matrix of the same type as the destination}}
// MASK: error: coop_mat_mulAdd operands must be a constant coop_matrix_operands_t value
// BITS: error: coop_mat_mulAdd operands contain unknown bits
// SIGNED: error: coop_mat_mulAdd Matrix{{A|B|C|Result}}SignedComponents requires an integer matrix
// I8: error: cooperative matrices of 8-bit integers require -int8 support

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;
typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_A))) mat_a_t;
typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_B))) mat_b_t;
typedef int __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                     CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_int_t;
typedef uchar __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_u8_t;

kernel void errors(global float *out_buf, global float *in_buf, int seed_val,
                   constant float *const_buf) {
  mat_acc_t m;
  mat_acc_t res;
  mat_int_t other;

  res = coop_mat_init(res, 0.0f);

#if defined(PRIVATE_PTR)
  float buf[16];
  m = coop_mat_load(buf, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
#elif defined(CONSTANT_LOAD)
  res = coop_mat_load(const_buf, res, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
#elif defined(CONSTANT_STORE)
  coop_mat_store(const_buf, res, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
#elif defined(INIT_MISMATCH)
  other = coop_mat_init(other, 2.5f);
#elif defined(INIT_MATRIX_MISMATCH)
  m = coop_mat_init(m, 0.0f);
  other = coop_mat_init(other, m);
#elif defined(MULADD_MASK)
  mat_a_t a;
  mat_b_t b;
  a = coop_mat_load(in_buf, a, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  b = coop_mat_load(in_buf, b, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  uint mask_val = (uint)seed_val;
  res = coop_mat_mulAdd(a, b, res, mask_val);
#elif defined(MULADD_MASK_BITS)
  mat_a_t a;
  mat_b_t b;
  a = coop_mat_load(in_buf, a, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  b = coop_mat_load(in_buf, b, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  res = coop_mat_mulAdd(a, b, res, (coop_matrix_operands_t)0x20);
#elif defined(MULADD_SIGNED_FLOAT)
  mat_a_t a;
  mat_b_t b;
  a = coop_mat_load(in_buf, a, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  b = coop_mat_load(in_buf, b, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  res = coop_mat_mulAdd(a, b, res, CLK_COOPERATIVE_MATRIX_OPERAND_MATRIX_A_SIGNED);
#elif defined(INT8_MATRIX)
  mat_u8_t u;
  u = coop_mat_init(u, (uchar)0);
  coop_mat_store(out_buf, u, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
#endif

  coop_mat_store(out_buf, res, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
