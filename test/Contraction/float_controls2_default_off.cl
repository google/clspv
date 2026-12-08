// RUN: clspv %target %s -o %t.spv --spv-khr-float-controls2 --spv-version=1.3 --signed-zero-inf-nan-preserve=32
// RUN: spirv-dis %t.spv -o %t.spvasm
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.1spv1.3 %t.spv

// Without 'contract' flags and without -cl-mad-enable, nothing may contract.

// CHECK: OpExecutionModeId {{.*}} FPFastMathDefault %float %uint_0
// CHECK-NOT: FPFastMathMode
// CHECK-NOT: NoContraction

#pragma OPENCL FP_CONTRACT OFF
kernel void test(global float *out, global float *a, global float *b,
                 global float *c) {
  int i = get_global_id(0);
  out[i] = a[i] * b[i] + c[i];
}
