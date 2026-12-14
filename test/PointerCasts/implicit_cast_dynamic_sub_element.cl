// RUN: clspv %s -o %t.spv -arch=spir64
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: FileCheck %s < %t2.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.spv

// RUN: clspv %s -o %t.spv -arch=spir64 -physical-storage-buffers
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: FileCheck %s < %t2.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// Because only the low 32 bits of in[j] are used, LLVM narrows that load to
// uint and clspv types the buffer as uint. Verify that the uint at dynamic byte
// offset 8 * j + 4 from &in[i] (the high half of in[i + j]) is loaded at uint
// index 2 * i + ((2 * j) | 1) rather than dropping the 4-byte offset.

// CHECK-DAG: [[uint:%[^ ]+]] = OpTypeInt 32 0
// CHECK-DAG: [[ulong:%[^ ]+]] = OpTypeInt 64 0
// CHECK-DAG: [[ulong_1:%[^ ]+]] = OpConstant [[ulong]] 1
// CHECK-DAG: [[uint_1:%[^ ]+]] = OpConstant [[uint]] 1
// CHECK: [[i_ul:%[^ ]+]] = OpUConvert [[ulong]]
// CHECK: [[i2:%[^ ]+]] = OpShiftLeftLogical [[ulong]] [[i_ul]] [[ulong_1]]
// CHECK: [[j_ul:%[^ ]+]] = OpUConvert [[ulong]]
// CHECK: [[j2:%[^ ]+]] = OpShiftLeftLogical [[ulong]] [[j_ul]] [[ulong_1]]
// CHECK: [[a_ptr:%[^ ]+]] = Op{{(Ptr)?}}AccessChain {{.*}} [[j2]]
// CHECK: [[a_lo:%[^ ]+]] = OpLoad [[uint]] [[a_ptr]]
// CHECK: [[j2_u:%[^ ]+]] = OpShiftLeftLogical [[uint]] {{%[^ ]+}} [[uint_1]]
// CHECK: [[j2_m:%[^ ]+]] = OpBitwiseAnd [[uint]] [[j2_u]]
// CHECK: [[j2_1:%[^ ]+]] = OpBitwiseOr [[uint]] [[j2_m]] [[uint_1]]
// CHECK: [[j2_1_ul:%[^ ]+]] = OpUConvert [[ulong]] [[j2_1]]
// CHECK: [[b_idx:%[^ ]+]] = OpIAdd [[ulong]] [[i2]] [[j2_1_ul]]
// CHECK: [[b_ptr:%[^ ]+]] = Op{{(Ptr)?}}AccessChain {{.*}} [[b_idx]]
// CHECK: [[b_hi:%[^ ]+]] = OpLoad [[uint]] [[b_ptr]]
// CHECK: OpIAdd [[uint]] [[b_hi]] [[a_lo]]

kernel void foo(global ulong *in, global uint *out, uint i, uint j) {
  global char *p = (global char *)&in[i];
  ulong a = in[j];
  uint b_hi = *(global uint *)(p + (8 * j + 4));
  *out = b_hi + (uint)a;
}
