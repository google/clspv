// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -Dcl_intel_subgroups -Dcl_intel_subgroups_short -long-vector -arch=spirv32 -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s --check-prefixes=CHECK,CHECK-32 < %t.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv
// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -spv-version=1.5 -Dcl_intel_subgroups -Dcl_intel_subgroups_short -long-vector -arch=spirv64 -o %t64.spv
// RUN: spirv-dis -o %t64.spvasm %t64.spv
// RUN: FileCheck %s --check-prefixes=CHECK,CHECK-64 < %t64.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t64.spv

// Verifies standalone intel_sub_group_block_read* lowering:
// 1. Scalar _us read uses SubgroupLocalInvocationId directly without loading
//    SubgroupMaxSize or applying row-stride arithmetic.
// 2. Multi-row block reads (_us2, _ui4, 8) load the SubgroupMaxSize spec
//    constant variable and scale/add it in pointer-index width into indices
//    feeding OpAccessChain.
// 3. A shared constant-offset GEP feeding both a loop pointer PHI block read
//    and a direct block read lowers cleanly without VariablePointers or
//    dangling dead-pointer tracking.

// CHECK-NOT: OpCapability VariablePointers
// CHECK: OpCapability GroupNonUniform
// CHECK-NOT: OpCapability VariablePointers
// CHECK: [[extinst:%[a-zA-Z0-9_]+]] = OpExtInstImport "NonSemantic.ClspvReflection.{{[0-9]+}}"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_scalar:%[a-zA-Z0-9_]+]] "test_block_read_scalar"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_multi:%[a-zA-Z0-9_]+]] "test_block_read_multi"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_shared_gep:%[a-zA-Z0-9_]+]] "test_block_read_shared_gep_loop_phi"
// CHECK-DAG: OpDecorate [[sg_lid_var:%[a-zA-Z0-9_]+]] BuiltIn SubgroupLocalInvocationId
// CHECK-DAG: OpDecorate [[max_sg_const:%[a-zA-Z0-9_]+]] SpecId 3
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-64-DAG: [[ulong:%[a-zA-Z0-9_]+]] = OpTypeInt 64 0
// CHECK-DAG: [[void:%[a-zA-Z0-9_]+]] = OpTypeVoid
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3{{$}}
// CHECK-64-DAG: [[ulong_3:%[a-zA-Z0-9_]+]] = OpConstant [[ulong]] 3{{$}}
// CHECK-DAG: [[max_sg_const]] = OpSpecConstant [[uint]] 1
// CHECK-DAG: [[ptr_priv_uint:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[uint]]
// CHECK: [[max_sg_var:%[a-zA-Z0-9_]+]] = OpVariable [[ptr_priv_uint]] Private [[max_sg_const]]

// CHECK: [[fn_scalar]] = OpFunction
// CHECK-NOT: OpLoad [[uint]] [[max_sg_var]]
// CHECK-NOT: OpIAdd
// CHECK-NOT: OpIMul
// CHECK: [[scalar_lid:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[sg_lid_var]]
// CHECK-64: [[scalar_idx:%[a-zA-Z0-9_]+]] = OpUConvert [[ulong]] [[scalar_lid]]
// CHECK-NOT: OpLoad [[uint]] [[max_sg_var]]
// CHECK-NOT: OpIAdd
// CHECK-NOT: OpIMul
// CHECK-32: OpAccessChain {{.*}} [[scalar_lid]]{{( |$)}}
// CHECK-64: OpAccessChain {{.*}} [[scalar_idx]]{{( |$)}}
// CHECK-NOT: OpLoad [[uint]] [[max_sg_var]]
// CHECK-NOT: OpIAdd
// CHECK-NOT: OpIMul
// CHECK: OpFunctionEnd

// CHECK: [[fn_multi]] = OpFunction
// CHECK: [[max_sg:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[max_sg_var]]
// CHECK-64: [[max_sg_idx:%[a-zA-Z0-9_]+]] = OpUConvert [[ulong]] [[max_sg]]
// CHECK-32-DAG: OpIAdd [[uint]] {{.*}}[[max_sg]]{{( |$)}}
// CHECK-32-DAG: [[row3:%[a-zA-Z0-9_]+]] = OpIMul [[uint]] [[max_sg]] [[uint_3]]
// CHECK-64-DAG: OpIAdd [[ulong]] {{.*}}[[max_sg_idx]]{{( |$)}}
// CHECK-64-DAG: [[row3:%[a-zA-Z0-9_]+]] = OpIMul [[ulong]] [[max_sg_idx]] [[ulong_3]]
// CHECK-32: [[idx3:%[a-zA-Z0-9_]+]] = OpIAdd [[uint]] {{.*}}[[row3]]{{( |$)}}
// CHECK-64: [[idx3:%[a-zA-Z0-9_]+]] = OpIAdd [[ulong]] {{.*}}[[row3]]{{( |$)}}
// CHECK: OpAccessChain {{.*}} [[idx3]]{{( |$)}}
// CHECK: OpFunctionEnd

// CHECK: [[fn_shared_gep]] = OpFunction
// CHECK: OpLoopMerge
// CHECK: OpAccessChain
// CHECK: OpFunctionEnd
// CHECK: OpExtInst [[void]] [[extinst]] SpecConstantSubgroupMaxSize [[uint_3]]

#pragma OPENCL EXTENSION cl_khr_subgroups : enable

kernel void test_block_read_scalar(global const ushort *src_us,
                                   global ushort *out_us) {
  uint lid = get_sub_group_local_id();
  ushort s1 = intel_sub_group_block_read_us(src_us);
  out_us[lid] = s1;
}

kernel void test_block_read_multi(global const ushort *src_us,
                                  global const uint *src_ui,
                                  global ushort *out_us,
                                  global uint *out_ui) {
  uint lid = get_sub_group_local_id();
  ushort2 s2 = intel_sub_group_block_read_us2(src_us + 16);
  uint4 u4 = intel_sub_group_block_read_ui4(src_ui);
  uint8 u8 = intel_sub_group_block_read8(src_ui + 64);
  out_us[lid] = s2.x + s2.y;
  out_ui[lid] = u4.x + u4.y + u4.z + u4.w +
                u8.s0 + u8.s1 + u8.s2 + u8.s3 +
                u8.s4 + u8.s5 + u8.s6 + u8.s7;
}

kernel void test_block_read_shared_gep_loop_phi(global const ushort *src_us,
                                                global ushort *out_us,
                                                int K) {
  uint lid = get_sub_group_local_id();
  global const ushort *p = src_us + 16;
  ushort acc = 0;
  for (int k = 0; k < K; ++k) {
    acc += intel_sub_group_block_read_us(p);
    p += 32;
  }
  acc += intel_sub_group_block_read_us(src_us + 16);
  out_us[lid] = acc;
}
