// RUN: clspv %target %s -constant-args-ubo -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s --check-prefixes=CHECK,O2 --implicit-check-not="OpSelect %_ptr_" --implicit-check-not="OpPhi %_ptr_" --implicit-check-not=OpFunctionCall --implicit-check-not=VariablePointers < %t.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.spv
//
// RUN: clspv %target %s -constant-args-ubo -O0 -o %t.o0.spv
// RUN: spirv-dis -o %t.o0.spvasm %t.o0.spv
// RUN: FileCheck %s --check-prefixes=CHECK,O0 --implicit-check-not="OpSelect %_ptr_" --implicit-check-not="OpPhi %_ptr_" --implicit-check-not="OpFunctionCall %v4uint" --implicit-check-not=VariablePointers < %t.o0.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.o0.spv

struct Pair4 {
  int4 a;
  int4 b;
};

static constant int4 b4[3] = {(int4)(1), (int4)(2), (int4)(3)};
static constant struct Pair4 s4 = {(int4)(1), (int4)(2)};

__attribute__((noinline)) static int4 foo_ubo(constant int4 *p, size_t x) {
  return p[x];
}

__attribute__((noinline)) static int4 rd_ubo_int4(constant int4 *p) {
  return *p;
}

// #1020 + -constant-args-ubo: select between UBO arg and module constant.
kernel void test_1020_ubo(global int4 *out, constant int4 *other, int x) {
  size_t gid = get_global_id(0);
  out[gid] = foo_ubo(x > 5 ? other : b4, gid);
}

// #208 + -constant-args-ubo: select between two Uniform buffer kernel args.
kernel void test_208_ubo(global int4 *out, constant int4 *in1, constant int4 *in2,
                         int x) {
  size_t gid = get_global_id(0);
  out[gid] = foo_ubo(x > 5 ? in1 : in2, gid);
}

// Branch-local GEP PHI under -constant-args-ubo.
kernel void test_phi_ubo(global int4 *out, constant int4 *in1, int x) {
  size_t gid = get_global_id(0);
  constant int4 *p;
  if (x > 5) {
    barrier(CLK_LOCAL_MEM_FENCE);
    p = in1 + gid;
  } else {
    p = b4 + 1;
  }
  out[gid] = *p;
}

// Struct-field select between UBO struct arg and Private struct constant.
kernel void test_struct_ubo(global int4 *out, constant struct Pair4 *in1,
                            int c0, int c1) {
  constant struct Pair4 *p0 = c0 ? &s4 : in1;
  constant int4 *p1 = c1 ? &p0->b : &p0->a;
  *out = rd_ubo_int4(p1);
}

// CHECK-DAG: OpEntryPoint GLCompute [[fn_1020:%[a-zA-Z0-9_]+]] "test_1020_ubo"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_208:%[a-zA-Z0-9_]+]] "test_208_ubo"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_phi:%[a-zA-Z0-9_]+]] "test_phi_ubo"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_struct:%[a-zA-Z0-9_]+]] "test_struct_ubo"
// CHECK-DAG: [[void:%[a-zA-Z0-9_]+]] = OpTypeVoid
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[v4uint:%[a-zA-Z0-9_]+]] = OpTypeVector [[uint]] 4
// CHECK-DAG: [[uint_0:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 0
// CHECK-DAG: [[uint_1:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 1
// CHECK-DAG: [[uint_3:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 3
// CHECK-DAG: [[arr_v4uint_3:%[a-zA-Z0-9_]+]] = OpTypeArray [[v4uint]] [[uint_3]]
// CHECK-DAG: [[ptr_priv_arr:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[arr_v4uint_3]]
// CHECK-DAG: [[pair4_ty:%_struct_[0-9]+]] = OpTypeStruct [[v4uint]] [[v4uint]]
// CHECK-DAG: [[ptr_priv_pair4:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[pair4_ty]]
// CHECK-DAG: [[ptr_priv_v4uint:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[v4uint]]
// CHECK-DAG: [[ptr_priv_uint:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[uint]]
// CHECK-DAG: [[ptr_ubo_v4uint:%[a-zA-Z0-9_]+]] = OpTypePointer Uniform [[v4uint]]
// CHECK-DAG: [[ptr_sb_v4uint:%[a-zA-Z0-9_]+]] = OpTypePointer StorageBuffer [[v4uint]]
// CHECK-DAG: [[b4_var:%[a-zA-Z0-9_]+]] = OpVariable [[ptr_priv_arr]] Private
// CHECK-DAG: [[s4_var:%[a-zA-Z0-9_]+]] = OpVariable [[ptr_priv_pair4]] Private
//
// CHECK: [[fn_1020]] = OpFunction [[void]] None
// CHECK: [[priv1_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_v4uint]] [[b4_var]]
// CHECK: [[priv1_ld:%[a-zA-Z0-9_]+]] = OpLoad [[v4uint]] [[priv1_ptr]]
// CHECK: [[phi1:%[a-zA-Z0-9_]+]] = OpPhi [[v4uint]] [[priv1_ld]]
// CHECK: [[ubo1_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]]
// CHECK: [[ubo1_ld:%[a-zA-Z0-9_]+]] = OpLoad [[v4uint]] [[ubo1_ptr]]
// CHECK: OpPhi [[v4uint]] [[phi1]] {{.*}} [[ubo1_ld]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_208]] = OpFunction [[void]] None
// CHECK: [[ubo2a_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]]
// CHECK: [[ubo2a_ld:%[a-zA-Z0-9_]+]] = OpLoad [[v4uint]] [[ubo2a_ptr]]
// CHECK: [[phi2:%[a-zA-Z0-9_]+]] = OpPhi [[v4uint]] [[ubo2a_ld]]
// CHECK: [[ubo2b_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]]
// CHECK: [[ubo2b_ld:%[a-zA-Z0-9_]+]] = OpLoad [[v4uint]] [[ubo2b_ptr]]
// CHECK: OpPhi [[v4uint]] [[phi2]] {{.*}} [[ubo2b_ld]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_phi]] = OpFunction [[void]] None
// CHECK: [[ubo3_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]]
// CHECK: [[priv3_el:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[b4_var]]
// CHECK: OpLoad [[uint]] [[priv3_el]]
// CHECK: [[phi3:%[a-zA-Z0-9_]+]] = OpPhi [[v4uint]]
// CHECK: [[ubo3_ld:%[a-zA-Z0-9_]+]] = OpLoad [[v4uint]] [[ubo3_ptr]]
// CHECK: OpPhi [[v4uint]] [[phi3]] {{.*}} [[ubo3_ld]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_struct]] = OpFunction [[void]] None
// CHECK: [[st_out:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_v4uint]]
// CHECK: [[st_u0:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]] {{.*}} [[uint_0]] [[uint_0]]
// O2: [[st_pb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[s4_var]] [[uint_1]] [[uint_0]]
// O2: OpLoad [[uint]] [[st_pb]]
// O2: [[st_u1:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]] {{.*}} [[uint_0]] [[uint_1]]
// O2: OpLoad [[v4uint]] [[st_u1]]
// O2: [[st_pa:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_v4uint]] [[s4_var]] [[uint_0]]
// O2: OpLoad [[v4uint]] [[st_pa]]
// O2: OpLoad [[v4uint]] [[st_u0]]
// O0: OpLoad [[v4uint]] [[st_u0]]
// O0: [[st_pa:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_v4uint]] [[s4_var]] [[uint_0]]
// O0: OpLoad [[v4uint]] [[st_pa]]
// O0: [[st_u1:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_ubo_v4uint]] {{.*}} [[uint_0]] [[uint_1]]
// O0: OpLoad [[v4uint]] [[st_u1]]
// O0: [[st_pb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[s4_var]] [[uint_1]] [[uint_0]]
// O0: OpLoad [[uint]] [[st_pb]]
// O0: [[st_inner:%[a-zA-Z0-9_]+]] = OpPhi [[v4uint]]
// O0: [[st_res:%[a-zA-Z0-9_]+]] = OpPhi [[v4uint]] [[st_inner]]
// O2: [[st_res:%[a-zA-Z0-9_]+]] = OpPhi [[v4uint]]
// CHECK: OpStore [[st_out]] [[st_res]]
// CHECK: OpFunctionEnd
