// RUN: clspv %target %s -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s --check-prefixes=CHECK,O2 --implicit-check-not="OpSelect %_ptr_Private" --implicit-check-not="OpPhi %_ptr_Private" < %t.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.spv
//
// RUN: clspv %target -O0 %s -o %t.o0.spv
// RUN: spirv-dis -o %t.o0.spvasm %t.o0.spv
// RUN: FileCheck %s --check-prefixes=CHECK,O0 --implicit-check-not="OpSelect %_ptr_Private" --implicit-check-not="OpPhi %_ptr_Private" < %t.o0.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.o0.spv

struct Pair {
  int a;
  int b;
};

struct Mixed {
  int a;
  float f;
  int b;
};

static constant int const_array[] = {0, 1, 2, 3};
static constant int b[5] = {1, 2, 3, 4, 5};
static constant int c[3] = {6, 7, 8};
static constant struct Pair const_pair = {10, 20};
static constant struct Mixed const_mixed = {10, 1.5f, 20};

__attribute__((noinline)) static void
helper_211(__global int *data, __constant int *c1, __constant int *c2, int x) {
  __constant int *p = (x == 0) ? c1 : c2;
  *data = *p;
}

__attribute__((noinline)) static int foo_1020(constant int *p, size_t x) {
  return p[x];
}

__attribute__((noinline)) static int bar_direct(constant int *p, size_t x) {
  return p[x];
}

__attribute__((noinline)) static constant int *get_b(size_t x) {
  return &b[x];
}

__attribute__((noinline)) static int rd_int(constant int *p) { return *p; }

__kernel void test_211(__global int *data, __constant int *const_arg, int x) {
  helper_211(data, const_array, const_arg, x);
}

// Unaffected call site passing two StorageBuffer args keeps OpFunctionCall.
__kernel void test_211_sb_only(__global int *data, __constant int *a1,
                               __constant int *a2, int x) {
  helper_211(data, a1, a2, x);
}

kernel void test_1020(global int *out, constant int *other, int x) {
  size_t gid = get_global_id(0);
  out[gid] = foo_1020(x > 5 ? other : b, gid);
}

kernel void test_two_const(global int *out, int cond, uint x) {
  size_t gid = get_global_id(0);
  out[gid] = foo_1020(cond > 5 ? b : c, x);
}

kernel void test_ifelse_phi(global int *out, constant int *other, int x) {
  size_t gid = get_global_id(0);
  constant int *p;
  if (x > 5) {
    barrier(CLK_LOCAL_MEM_FENCE);
    p = other + gid;
  } else {
    p = b + 2;
  }
  out[gid] = *p;
}

kernel void test_3way_phi(global int *out, constant int *other, int x) {
  size_t gid = get_global_id(0);
  constant int *p;
  if (x == 0) {
    barrier(CLK_LOCAL_MEM_FENCE);
    p = other + gid;
  } else if (x == 1) {
    barrier(CLK_LOCAL_MEM_FENCE);
    p = b + (gid & 3);
  } else {
    p = c + 1;
  }
  out[gid] = *p;
}

kernel void test_ret_helper(global int *out, constant int *other, int x) {
  size_t gid = get_global_id(0);
  constant int *p = (x > 5) ? other : get_b(gid & 3);
  out[gid] = *p;
}

kernel void test_struct_copy(global struct Pair *out, constant struct Pair *in,
                             int cond) {
  constant struct Pair *p = cond > 0 ? in : &const_pair;
  *out = *p;
}

kernel void test_direct_noinline(global int *out, uint x) {
  size_t gid = get_global_id(0);
  out[gid] = bar_direct(b, (size_t)x + gid);
}

kernel void test_struct_field_select(global int *out,
                                     constant struct Mixed *arg, int c0,
                                     int c1) {
  constant struct Mixed *p0 = c0 ? &const_mixed : arg;
  constant int *p1 = c1 ? &p0->b : &p0->a;
  *out = rd_int(p1);
}

// CHECK-DAG: OpEntryPoint GLCompute [[fn_211:%[a-zA-Z0-9_]+]] "test_211"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_211_sb:%[a-zA-Z0-9_]+]] "test_211_sb_only"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_1020:%[a-zA-Z0-9_]+]] "test_1020"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_two_const:%[a-zA-Z0-9_]+]] "test_two_const"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_ifelse:%[a-zA-Z0-9_]+]] "test_ifelse_phi"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_3way:%[a-zA-Z0-9_]+]] "test_3way_phi"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_ret:%[a-zA-Z0-9_]+]] "test_ret_helper"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_struct:%[a-zA-Z0-9_]+]] "test_struct_copy"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_direct:%[a-zA-Z0-9_]+]] "test_direct_noinline"
// CHECK-DAG: OpEntryPoint GLCompute [[fn_struct_field:%[a-zA-Z0-9_]+]] "test_struct_field_select"
// CHECK-DAG: [[void:%[a-zA-Z0-9_]+]] = OpTypeVoid
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[ulong:%[a-zA-Z0-9_]+]] = OpTypeInt 64 0
// CHECK-DAG: [[uint_0:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 0
// CHECK-DAG: [[uint_2:%[a-zA-Z0-9_]+]] = OpConstant [[uint]] 2
// CHECK-DAG: [[ptr_priv_uint:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[uint]]
// CHECK-DAG: [[ptr_sb_uint:%[a-zA-Z0-9_]+]] = OpTypePointer StorageBuffer [[uint]]
// CHECK-DAG: [[ptr_sb_ulong:%[a-zA-Z0-9_]+]] = OpTypePointer StorageBuffer [[ulong]]
// CHECK-DAG: [[pair_ty:%_struct_[0-9]+]] = OpTypeStruct [[uint]] [[uint]]
// CHECK-DAG: [[ptr_priv_pair:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[pair_ty]]
// CHECK-DAG: [[pair_var:%[a-zA-Z0-9_]+]] = OpVariable [[ptr_priv_pair]] Private
// CHECK-DAG: [[mixed_ty:%_struct_[0-9]+]] = OpTypeStruct [[uint]] [[float]] [[uint]]
// CHECK-DAG: [[ptr_priv_mixed:%[a-zA-Z0-9_]+]] = OpTypePointer Private [[mixed_ty]]
// CHECK-DAG: [[mixed_var:%[a-zA-Z0-9_]+]] = OpVariable [[ptr_priv_mixed]] Private
//
// CHECK: [[fn_211]] = OpFunction [[void]] None
// CHECK-NOT: OpFunctionCall
// CHECK: [[out211:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// CHECK: [[sb211:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// CHECK: [[sb211_ld:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[sb211]]
// CHECK: [[phi211:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[sb211_ld]]
// CHECK: [[priv211:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// CHECK: [[priv211_ld:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[priv211]]
// CHECK: [[res211:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[phi211]] {{.*}} [[priv211_ld]]
// CHECK: OpStore [[out211]] [[res211]]
// CHECK-NOT: OpFunctionCall
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_211_sb]] = OpFunction [[void]] None
// CHECK: OpFunctionCall [[void]] [[helper_211:%[a-zA-Z0-9_]+]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_1020]] = OpFunction [[void]] None
// CHECK: [[priv1020:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// CHECK: [[priv1020_ld:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[priv1020]]
// CHECK: [[phi1020:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[priv1020_ld]]
// CHECK: [[sb1020:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// CHECK: [[sb1020_ld:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[sb1020]]
// CHECK: OpPhi [[uint]] [[phi1020]] {{.*}} [[sb1020_ld]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_two_const]] = OpFunction [[void]] None
// CHECK: [[p2c_1:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// CHECK: [[l2c_1:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[p2c_1]]
// CHECK: [[phi2c:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[l2c_1]]
// CHECK: [[p2c_2:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// CHECK: [[l2c_2:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[p2c_2]]
// CHECK: OpPhi [[uint]] [[phi2c]] {{.*}} [[l2c_2]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_ifelse]] = OpFunction [[void]] None
// CHECK-DAG: [[ie_priv:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// CHECK-DAG: [[ie_sb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// CHECK: [[ie_ld1:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[ie_priv]]
// CHECK: [[ie_phi1:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[ie_ld1]]
// CHECK: [[ie_ld2:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[ie_sb]]
// CHECK: OpPhi [[uint]] [[ie_phi1]] {{.*}} [[ie_ld2]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_3way]] = OpFunction [[void]] None
// O2: [[w3_c:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O2: [[w3_sb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// O2: [[w3_b:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O2: [[w3_ld1:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[w3_sb]]
// O2: [[w3_phi1:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[w3_ld1]]
// O2: [[w3_ld2:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[w3_b]]
// O2: [[w3_phi2:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[w3_ld2]] {{.*}} [[w3_phi1]]
// O2: [[w3_phi3:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[w3_phi2]]
// O2: [[w3_ld3:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[w3_c]]
// O2: OpPhi [[uint]] [[w3_phi3]] {{.*}} [[w3_ld3]]
// O0: [[w3_sb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// O0: [[w3_b:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O0: [[w3_c:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O0: [[w3_ld1:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[w3_c]]
// O0: [[w3_phi1:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[w3_ld1]]
// O0: [[w3_ld2:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[w3_b]]
// O0: [[w3_phi2:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[w3_ld2]] {{.*}} [[w3_phi1]]
// O0: [[w3_phi3:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[w3_phi2]]
// O0: [[w3_ld3:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[w3_sb]]
// O0: OpPhi [[uint]] [[w3_phi3]] {{.*}} [[w3_ld3]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_ret]] = OpFunction [[void]] None
// CHECK: [[ret_sb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// CHECK: [[ret_priv:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O2: [[ret_ld1:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[ret_sb]]
// O2: [[ret_phi1:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[ret_ld1]]
// O2: [[ret_ld2:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[ret_priv]]
// O2: OpPhi [[uint]] [[ret_phi1]] {{.*}} [[ret_ld2]]
// O0: [[ret_ld1:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[ret_priv]]
// O0: [[ret_phi1:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[ret_ld1]]
// O0: [[ret_ld2:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[ret_sb]]
// O0: OpPhi [[uint]] [[ret_phi1]] {{.*}} [[ret_ld2]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_struct]] = OpFunction [[void]] None
// CHECK: [[st_out:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_ulong]]
// CHECK: [[st_in:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_ulong]]
// CHECK: OpLoad [[pair_ty]] [[pair_var]]
// CHECK: [[st_phi:%[a-zA-Z0-9_]+]] = OpPhi [[ulong]]
// CHECK: [[st_sb_ld:%[a-zA-Z0-9_]+]] = OpLoad [[ulong]] [[st_in]]
// CHECK: [[st_res:%[a-zA-Z0-9_]+]] = OpPhi [[ulong]] [[st_phi]] {{.*}} [[st_sb_ld]]
// CHECK: OpStore [[st_out]] [[st_res]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_direct]] = OpFunction [[void]] None
// CHECK: [[bar_arg:%[a-zA-Z0-9_]+]] = OpIAdd
// CHECK: OpFunctionCall [[uint]] [[bar_direct:%[a-zA-Z0-9_]+]] [[bar_arg]]
// CHECK: OpFunctionEnd
//
// CHECK: [[fn_struct_field]] = OpFunction [[void]] None
// CHECK-NOT: OpFunctionCall
// CHECK: [[sf_out:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]]
// CHECK: [[sf_sb0:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]] {{.*}} [[uint_0]] [[uint_0]]
// O2: [[sf_pb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[mixed_var]] [[uint_2]]
// O2: OpLoad [[uint]] [[sf_pb]]
// O2: [[sf_sb2:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]] {{.*}} [[uint_0]] [[uint_2]]
// O2: OpLoad [[uint]] [[sf_sb2]]
// O2: [[sf_pa:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[mixed_var]] [[uint_0]]
// O2: OpLoad [[uint]] [[sf_pa]]
// O2: OpLoad [[uint]] [[sf_sb0]]
// O0: OpLoad [[uint]] [[sf_sb0]]
// O0: [[sf_pa:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[mixed_var]] [[uint_0]]
// O0: OpLoad [[uint]] [[sf_pa]]
// O0: [[sf_sb2:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_sb_uint]] {{.*}} [[uint_0]] [[uint_2]]
// O0: OpLoad [[uint]] [[sf_sb2]]
// O0: [[sf_pb:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]] [[mixed_var]] [[uint_2]]
// O0: [[sf_pb_ld:%[a-zA-Z0-9_]+]] = OpLoad [[uint]] [[sf_pb]]
// O0: [[sf_inner:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[sf_pb_ld]]
// O0: [[sf_res:%[a-zA-Z0-9_]+]] = OpPhi [[uint]] [[sf_inner]]
// O2: [[sf_res:%[a-zA-Z0-9_]+]] = OpPhi [[uint]]
// CHECK: OpStore [[sf_out]] [[sf_res]]
// CHECK-NOT: OpFunctionCall
// CHECK: OpFunctionEnd
//
// O2: [[bar_direct]] = OpFunction [[uint]] DontInline
// O2: [[bd_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O2: OpLoad [[uint]] [[bd_ptr]]
// O2: OpFunctionEnd
// O2: [[helper_211]] = OpFunction [[void]] DontInline
// O2: OpSelect [[ptr_sb_uint]]
// O2: OpFunctionEnd
//
// O0: [[helper_211]] = OpFunction [[void]] DontInline
// O0: OpPhi [[ptr_sb_uint]]
// O0: OpFunctionEnd
// O0: [[bar_direct]] = OpFunction [[uint]] DontInline
// O0: [[bd_ptr:%[a-zA-Z0-9_]+]] = OpAccessChain [[ptr_priv_uint]]
// O0: OpLoad [[uint]] [[bd_ptr]]
// O0: OpFunctionEnd
