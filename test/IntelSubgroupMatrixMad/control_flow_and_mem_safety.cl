// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -cl-uniform-work-group-size -spv-version=1.3 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -coopmat-f16-acc -o %t.spv13.spv
// RUN: spirv-dis -o %t.spv13.spvasm %t.spv13.spv
// RUN: FileCheck %s < %t.spv13.spvasm
// RUN: spirv-val --target-env vulkan1.1 %t.spv13.spv
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -cl-uniform-work-group-size -spv-version=1.5 -vulkan-memory-model -cl-intel-subgroup-matrix-multiply-accumulate -long-vector -coopmat-f16-acc -o %t.spv15.spv
// RUN: spirv-dis -o %t.spv15.spvasm %t.spv15.spv
// RUN: FileCheck %s < %t.spv15.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv15.spv

// Regression tests for:
// 1. Portable staging of paired short4 calls with mixed Matrix A sources.
// 2. Hoisting convergent OpCooperativeMatrixStoreKHR out of divergent epilogue
//    blocks and divergent epilogue loops (do-while and for).
// 3. Rejecting divergent and unrelated PHIs from cooperative matrix promotion,
//    and expanding any cooperative matrix SelectInst back to CFG + OpPhi.
// 4. Caching duplicate SwitchInst incoming blocks when populating MatPhi.
// 5. Static Workgroup scratch sizing (512 bytes for reqd_work_group_size(16,1,1))
//    and safe handling of local memory writes without cross-lane user reads.

// CHECK-DAG: OpCapability CooperativeMatrixKHR
// CHECK-DAG: OpEntryPoint GLCompute [[fn_pair:%[a-zA-Z0-9_]+]] "test_short4_divergent_load_pairing"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_epilogue:%[a-zA-Z0-9_]+]] "test_f16acc_divergent_epilogue"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_diamond:%[a-zA-Z0-9_]+]] "test_uniform_diamond_no_select"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_div_phi:%[a-zA-Z0-9_]+]] "test_divergent_and_unrelated_phi"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_switch:%[a-zA-Z0-9_]+]] "test_switch_duplicate_incoming"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_unsync:%[a-zA-Z0-9_]+]] "test_unsync_local_write_no_fold"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_barrier:%[a-zA-Z0-9_]+]] "test_barrier_local_write_fold"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_div_dowhile:%[a-zA-Z0-9_]+]] "test_divergent_epilogue_do_while"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_div_for:%[a-zA-Z0-9_]+]] "test_divergent_epilogue_for"
// CHECK-DAG: OpString "{{.*}}intel_reqd_sub_group_size(16)"
// CHECK-DAG: [[half:%[a-zA-Z0-9_]+]] = OpTypeFloat 16
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2{{$}}
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-DAG: [[uint_8:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 8{{$}}
// CHECK-DAG: [[uint_16:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 16{{$}}
// CHECK-DAG: [[uint_512:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 512{{$}}
// CHECK-DAG: [[matCF32:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[float]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK-DAG: [[matCF16:%[a-zA-Z0-9_]+]] = OpTypeCooperativeMatrixKHR [[half]] [[uint_3]] [[uint_8]] [[uint_16]] [[uint_2]]
// CHECK-NOT: OpSpecConstantOp

// CHECK: [[fn_pair]] = OpFunction
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd

// CHECK: [[fn_epilogue]] = OpFunction
// CHECK: OpPhi [[matCF16]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF16]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpSelectionMerge
// CHECK: OpBranchConditional
// CHECK: OpStore
// CHECK: OpFunctionEnd

// CHECK: [[fn_diamond]] = OpFunction
// CHECK-NOT: OpSelect [[matCF32]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK-NOT: OpSelect [[matCF32]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK-NOT: OpSelect [[matCF32]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd

// CHECK: [[fn_div_phi]] = OpFunction
// CHECK-NOT: OpPhi [[matCF16]]
// CHECK-NOT: OpPhi [[matCF32]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF16]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK-NOT: OpPhi [[matCF16]]
// CHECK-NOT: OpPhi [[matCF32]]
// CHECK: OpFunctionEnd

// CHECK: [[fn_switch]] = OpFunction
// CHECK: OpCooperativeMatrixLoadKHR [[matCF32]]
// CHECK: OpPhi [[matCF32]]
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd

// CHECK: [[fn_unsync]] = OpFunction
// CHECK: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpFunctionEnd

// CHECK: [[fn_barrier]] = OpFunction
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpPhi [[matCF32]]
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixLoadKHR
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK-NOT: OpGroupNonUniformShuffle
// CHECK: OpFunctionEnd

// CHECK: [[fn_div_dowhile]] = OpFunction
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK-NOT: OpBranch
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpBranch
// CHECK: OpLoopMerge
// CHECK: OpBranchConditional
// CHECK: OpFunctionEnd

// CHECK: [[fn_div_for]] = OpFunction
// CHECK: OpCooperativeMatrixMulAddKHR [[matCF32]]
// CHECK-NOT: OpBranch
// CHECK: OpCooperativeMatrixStoreKHR
// CHECK: OpLoopMerge
// CHECK: OpFunctionEnd
// CHECK: OpExtInst {{.*}} WorkgroupVariableSize {{.*}} [[uint_512]]

#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_short4_divergent_load_pairing(global const ushort *A0,
                                               global const short4 *A1,
                                               global const int8 *B0,
                                               global const int8 *B1,
                                               global float *out) {
  uint lid = get_sub_group_local_id();
  short4 a0 = as_short4(intel_sub_group_block_read_us4(A0));
  short4 a1 = A1[get_global_id(0)];
  int8 b0 = B0[lid];
  int8 b1 = B1[lid];

  float4 r0 = intel_sub_group_f16_f16_matrix_mad_k16(a0, b0, (float4)(0.0f));
  float4 r1 = intel_sub_group_f16_f16_matrix_mad_k16(a1, b1, (float4)(0.0f));
  float4 r2 = intel_sub_group_f16_f16_matrix_mad_k16(a1, b0, (float4)(0.0f));
  float4 sum = r0 + r1 + r2;
  out[lid] = sum.x + sum.y + sum.z + sum.w;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_f16acc_divergent_epilogue(global const ushort *A,
                                           global const int8 *B,
                                           global half *out,
                                           int K,
                                           int N) {
  uint lid = get_sub_group_local_id();
  half8 acc = (half8)(0.0h);
  for (int k = 0; k < K; ++k) {
    short8 a = as_short8(intel_sub_group_block_read_us8(A + k * 128));
    acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[k * 16 + lid], acc);
  }
  if ((int)lid < N) {
    out[lid] = acc.s0;
  }
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_uniform_diamond_no_select(global const ushort *A0,
                                           global const ushort *A1,
                                           global const int8 *B0,
                                           global const int8 *B1,
                                           global float *out,
                                           int flag) {
  uint lid = get_sub_group_local_id();
  short8 a0 = as_short8(intel_sub_group_block_read_us8(A0));
  short8 a1 = as_short8(intel_sub_group_block_read_us8(A1));
  float8 c0 = intel_sub_group_f16_f16_matrix_mad_k16(a0, B0[lid], (float8)(0.0f));
  float8 acc;
  if (flag != 0) {
    acc = c0;
  } else {
    acc = (float8)(0.0f);
  }
  float8 c1 = intel_sub_group_f16_f16_matrix_mad_k16(a1, B1[lid], acc);
  out[lid] = c1.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_divergent_and_unrelated_phi(global const ushort *A,
                                             global const int8 *B,
                                             global half *out_h,
                                             global half *out_u,
                                             int N,
                                             int flag) {
  uint lid = get_sub_group_local_id();
  half8 unrelated = (half8)(0.0h);
  for (int i = 0; i < N; ++i) {
    if (flag != 0) {
      unrelated = (half8)(1.0h);
    }
  }
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  half8 c = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (half8)(0.0h));
  half8 r;
  if (lid < 8) {
    r = c;
  } else {
    r = (half8)(1.0h);
  }
  out_h[lid] = r.s0;
  out_u[lid] = unrelated.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_switch_duplicate_incoming(global const ushort *A0,
                                           global const ushort *A1,
                                           global const int8 *B,
                                           global float *out,
                                           int mode,
                                           int K) {
  uint lid = get_sub_group_local_id();
  short8 a0 = as_short8(intel_sub_group_block_read_us8(A0));
  float8 acc;
  switch (mode) {
  case 0:
  case 1:
    acc = (float8)(1.0f);
    break;
  default:
    acc = intel_sub_group_f16_f16_matrix_mad_k16(a0, B[lid], (float8)(0.0f));
    break;
  }
  for (int k = 0; k < K; ++k) {
    short8 ak = as_short8(intel_sub_group_block_read_us8(A1 + k * 128));
    acc = intel_sub_group_f16_f16_matrix_mad_k16(ak, B[k * 16 + lid], acc);
  }
  out[lid] = acc.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_unsync_local_write_no_fold(local short8 *tileA,
                                            global const short8 *srcA,
                                            global const int8 *B,
                                            global float *out) {
  uint lid = get_sub_group_local_id();
  tileA[lid] = srcA[lid];
  short8 a = tileA[lid];
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  out[lid] = acc.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_barrier_local_write_fold(local short8 *tileA,
                                          global const short8 *srcA,
                                          global const int8 *B,
                                          global float *out,
                                          int K) {
  uint lid = get_sub_group_local_id();
  float8 acc = (float8)(0.0f);
  for (int k = 0; k < K; ++k) {
    tileA[lid] = srcA[k * 16 + lid];
    barrier(CLK_LOCAL_MEM_FENCE);
    short8 a = tileA[lid];
    acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[k * 16 + lid], acc);
    barrier(CLK_LOCAL_MEM_FENCE);
  }
  out[lid] = acc.s0;
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_divergent_epilogue_do_while(global const ushort *A,
                                             global const int8 *B,
                                             global float *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  int i = 0;
  do {
    out[i * 16 + lid] = acc.s0;
    ++i;
  } while (i < (int)lid);
}

__attribute__((reqd_work_group_size(16, 1, 1)))
kernel void test_divergent_epilogue_for(global const ushort *A,
                                        global const int8 *B,
                                        global float *out) {
  uint lid = get_sub_group_local_id();
  short8 a = as_short8(intel_sub_group_block_read_us8(A));
  float8 acc = intel_sub_group_f16_f16_matrix_mad_k16(a, B[lid], (float8)(0.0f));
  for (int i = 0; i < (int)lid; ++i) {
    out[i * 16 + lid] = acc.s0;
  }
}
