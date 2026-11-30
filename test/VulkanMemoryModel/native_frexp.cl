// RUN: clspv %target %s -o %t.spv -vulkan-memory-model -spv-version=1.3 --use-native-builtins=frexp
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: FileCheck %s < %t2.spvasm
// RUN: spirv-val --target-env vulkan1.1 %t.spv

// RUN: clspv %target %s -o %t.spv -vulkan-memory-model -spv-version=1.3 --use-native-builtins=frexp --untyped-pointers
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: FileCheck %s --check-prefix=UNTYPED < %t2.spvasm
// RUN: spirv-val --target-env vulkan1.1 %t.spv

// CHECK: OpCapability VulkanMemoryModel
// CHECK: OpMemoryModel Logical Vulkan
// CHECK-DAG: [[float:%[a-zA-Z0-9_]+]] = OpTypeFloat 32
// CHECK-DAG: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK-DAG: [[v4float:%[a-zA-Z0-9_]+]] = OpTypeVector [[float]] 4
// CHECK-DAG: [[v4uint:%[a-zA-Z0-9_]+]] = OpTypeVector [[uint]] 4
// CHECK-DAG: [[struct_f:%[a-zA-Z0-9_]+]] = OpTypeStruct [[float]] [[uint]]
// CHECK-DAG: [[struct_v4:%[a-zA-Z0-9_]+]] = OpTypeStruct [[v4float]] [[v4uint]]

// Global scalar frexp lowered to FrexpStruct + non-private OpStore
// CHECK: [[res_g:%[a-zA-Z0-9_]+]] = OpExtInst [[struct_f]] {{.*}} FrexpStruct
// CHECK-NEXT: OpCompositeExtract [[float]] [[res_g]] 0
// CHECK-NEXT: [[exp_g:%[a-zA-Z0-9_]+]] = OpCompositeExtract [[uint]] [[res_g]] 1
// CHECK-NEXT: OpStore {{.*}} [[exp_g]] Aligned|NonPrivatePointer 4{{$}}

// Local scalar frexp lowered to FrexpStruct + non-private OpStore
// CHECK: [[res_l:%[a-zA-Z0-9_]+]] = OpExtInst [[struct_f]] {{.*}} FrexpStruct
// CHECK-NEXT: OpCompositeExtract [[float]] [[res_l]] 0
// CHECK-NEXT: [[exp_l:%[a-zA-Z0-9_]+]] = OpCompositeExtract [[uint]] [[res_l]] 1
// CHECK-NEXT: OpStore {{.*}} [[exp_l]] Aligned|NonPrivatePointer 4{{$}}

// Global vector frexp lowered to FrexpStruct + non-private OpStore
// CHECK: [[res_v:%[a-zA-Z0-9_]+]] = OpExtInst [[struct_v4]] {{.*}} FrexpStruct
// CHECK-NEXT: OpCompositeExtract [[v4float]] [[res_v]] 0
// CHECK-NEXT: [[exp_v:%[a-zA-Z0-9_]+]] = OpCompositeExtract [[v4uint]] [[res_v]] 1
// CHECK-NEXT: OpStore {{.*}} [[exp_v]] Aligned|NonPrivatePointer 16{{$}}

// Private exponent pointer stays Frexp (Function storage class is private)
// CHECK: OpExtInst [[float]] {{.*}} Frexp {{.*}}

// UNTYPED: OpCapability VulkanMemoryModel
// UNTYPED: OpMemoryModel Logical Vulkan
// UNTYPED: OpExtInst {{.*}} FrexpStruct
// UNTYPED: OpStore {{.*}} Aligned|NonPrivatePointer 4{{$}}
// UNTYPED: OpExtInst {{.*}} FrexpStruct
// UNTYPED: OpStore {{.*}} Aligned|NonPrivatePointer 4{{$}}
// UNTYPED: OpExtInst {{.*}} FrexpStruct
// UNTYPED: OpStore {{.*}} Aligned|NonPrivatePointer 16{{$}}
// UNTYPED: OpExtInst {{.*}} Frexp {{.*}}

kernel void test_frexp(global float *out_sig,
                       global int *out_exp,
                       global float4 *out_sig_v4,
                       global int4 *out_exp_v4,
                       local int *local_exp,
                       global const float *in,
                       global const float4 *in_v4) {
  size_t i = get_global_id(0);
  size_t li = get_local_id(0);
  int priv_exp = 0;
  float s_g = frexp(in[i], &out_exp[i]);
  float s_l = frexp(in[i], &local_exp[li]);
  barrier(CLK_LOCAL_MEM_FENCE);
  out_sig_v4[i] = frexp(in_v4[i], &out_exp_v4[i]);
  float s_p = frexp(in[i], &priv_exp);
  out_sig[i] = s_g + s_l + s_p + (float)(local_exp[li] + priv_exp);
}
