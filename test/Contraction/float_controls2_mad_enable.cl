// RUN: clspv %target %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 -cl-mad-enable --signed-zero-inf-nan-preserve=32
// RUN: spirv-dis %t.spv -o %t.spvasm
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

// -cl-mad-enable allows contraction of every fmul/fadd, without needing the
// 'contract' flag on the instructions.

// This includes fsub and fneg, which can also be fused into a multiply-add.

// CHECK-NOT: NoContraction
// CHECK-DAG: OpDecorate [[mul:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
// CHECK-DAG: OpDecorate [[add:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
// CHECK-DAG: OpDecorate [[mul2:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
// CHECK-DAG: OpDecorate [[sub:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
// CHECK-DAG: OpDecorate [[neg:%[a-zA-Z0-9_]+]] FPFastMathMode AllowContract
// CHECK-NOT: FPFastMathMode
// CHECK: [[mul]] = OpFMul
// CHECK: [[add]] = OpFAdd {{.*}} [[mul]]
// CHECK: [[mul2]] = OpFMul
// CHECK: [[sub]] = OpFSub {{.*}} [[mul2]]
// CHECK: [[neg]] = OpFNegate

#pragma OPENCL FP_CONTRACT OFF
kernel void test(global float *out, global float *a, global float *b,
                 global float *c) {
  int i = get_global_id(0);
  out[i] = a[i] * b[i] + c[i];
  out[i] = a[i] * c[i] - b[i];
  out[i] = -out[i];
}
