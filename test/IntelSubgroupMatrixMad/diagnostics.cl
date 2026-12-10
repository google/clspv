// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -DCHECK_MACROS_DISABLED -o %t.nomacros.spv
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-OPT-VMM
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-OPT-LV
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -Dcl_intel_subgroup_matrix_multiply_accumulate -Dcl_intel_subgroups_short -long-vector -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-IR-VMM
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -coopmat-f16-acc -fp16=0 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-F16ACC
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -DTEST_F16 -fp16=0 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-FP16
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -int8=0 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-INT8
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -DTEST_I8_U8 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-MIXED
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -DTEST_U8_I8 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-MIXED
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -DTEST_SG8 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-SGSIZE
// RUN: not clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -DTEST_SG32 -o %t.spv 2>&1 | FileCheck %s --check-prefix=ERR-SGSIZE
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -DTEST_SG16 -o %t.sg16.spv
// RUN: spirv-val --target-env vulkan1.2 %t.sg16.spv

// ERR-OPT-VMM: error: -cl-intel-subgroup-matrix-multiply-accumulate requires -vulkan-memory-model
// ERR-OPT-LV: error: -cl-intel-subgroup-matrix-multiply-accumulate requires -long-vector
// ERR-IR-VMM: error: matrix_mad builtins require -vulkan-memory-model
// ERR-F16ACC: error: Cannot use -coopmat-f16-acc if fp16 is not supported
// ERR-FP16: error: fp16 matrix_mad builtins require 16-bit floating-point support
// ERR-INT8: error: int8 matrix_mad builtins require 8-bit integer support
// ERR-MIXED: error: mixed-signedness int8 matrix_mad builtins (i8_u8, u8_i8) are not supported
// ERR-SGSIZE: error: matrix_mad builtins require subgroup size 16

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

#ifdef CHECK_MACROS_DISABLED
#if defined(cl_intel_subgroups) || defined(cl_intel_subgroups_short) || \
    defined(cl_intel_subgroup_matrix_multiply_accumulate)
#error "Intel subgroup/matrix_mad macros must not be defined by default"
#endif
kernel void test_macros_disabled(global int *out) {
  out[0] = 0;
}
#elif defined(TEST_F16)
kernel void test_f16_diag(global const ushort *A,
                          global const int8 *B,
                          global float *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 c = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = c.s0;
}
#elif defined(TEST_I8_U8)
kernel void test_i8_u8_diag(global const ushort *A,
                            global const uint8 *B,
                            global int *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  int8 c = intel_sub_group_i8_u8_matrix_mad_k32(a, B[lid], (int8)(0));
  out[lid] = c.s0;
}
#elif defined(TEST_U8_I8)
kernel void test_u8_i8_diag(global const ushort *A,
                            global const int8 *B,
                            global int *out) {
  uint lid = get_sub_group_local_id();
  ushort8 a = intel_sub_group_block_read_us8(A);
  int8 c = intel_sub_group_u8_i8_matrix_mad_k32(a, B[lid], (int8)(0));
  out[lid] = c.s0;
}
#elif defined(TEST_SG8)
__attribute__((intel_reqd_sub_group_size(8)))
kernel void test_sg8_diag(global const ushort *A,
                          global const int8 *B,
                          global float *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 c = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = c.s0;
}
#elif defined(TEST_SG32)
__attribute__((intel_reqd_sub_group_size(32)))
kernel void test_sg32_diag(global const ushort *A,
                           global const int8 *B,
                           global float *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 c = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = c.s0;
}
#elif defined(TEST_SG16)
__attribute__((intel_reqd_sub_group_size(16)))
kernel void test_sg16_ok(global const ushort *A,
                         global const int8 *B,
                         global float *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 c = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = c.s0;
}
#else
kernel void test_i8_diag(global const ushort *A,
                         global const int8 *B,
                         global int *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  int8 c = intel_sub_group_i8_i8_matrix_mad_k32(a, B[lid], (int8)(0));
  out[lid] = c.s0;
}
#endif
