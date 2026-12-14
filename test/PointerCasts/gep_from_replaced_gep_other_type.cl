// RUN: clspv %s -o %t.spv --physical-storage-buffers --arch=spir64 -spv-version=1.5
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: FileCheck %s < %t2.spvasm
// RUN: spirv-val --target-env vulkan1.2 %t.spv

// As in gep_from_replaced_gep.cl, but src[k].b[2] and dst[k].b[2] are accessed
// as ushort. The ushort load and store index into data as ushort at offsets
// 6 * (i + k) + 3 and 6 * (j + k) + 3, copying the bytes at offsets 6 and 7 of
// src[k] to dst[k] rather than offsets 4 and 5.

// CHECK-DAG: [[ushort:%[^ ]+]] = OpTypeInt 16 0
// CHECK-DAG: [[ulong:%[^ ]+]] = OpTypeInt 64 0
// CHECK-DAG: [[ulong_3:%[^ ]+]] = OpConstant [[ulong]] 3
// CHECK-DAG: [[ulong_6:%[^ ]+]] = OpConstant [[ulong]] 6
// CHECK: [[data:%[^ ]+]] = OpConvertUToPtr
// CHECK: [[i:%[^ ]+]] = OpUConvert [[ulong]]
// CHECK: [[j:%[^ ]+]] = OpUConvert [[ulong]]
// CHECK: [[k:%[^ ]+]] = OpUConvert [[ulong]]
// CHECK: [[src_k:%[^ ]+]] = OpIAdd [[ulong]] [[i]] [[k]]
// CHECK: [[src_k_off:%[^ ]+]] = OpIMul [[ulong]] [[src_k]] [[ulong_6]]
// CHECK: [[src_3_off:%[^ ]+]] = OpIAdd [[ulong]] [[src_k_off]] [[ulong_3]]
// CHECK: [[src_3:%[^ ]+]] = OpPtrAccessChain {{%[^ ]+}} [[data]] [[src_3_off]]
// CHECK: [[word_3:%[^ ]+]] = OpLoad [[ushort]] [[src_3]] Aligned 2
// CHECK: [[dst_k:%[^ ]+]] = OpIAdd [[ulong]] [[j]] [[k]]
// CHECK: [[dst_k_off:%[^ ]+]] = OpIMul [[ulong]] [[dst_k]] [[ulong_6]]
// CHECK: [[dst_3_off:%[^ ]+]] = OpIAdd [[ulong]] [[dst_k_off]] [[ulong_3]]
// CHECK: [[dst_3:%[^ ]+]] = OpPtrAccessChain {{%[^ ]+}} [[data]] [[dst_3_off]]
// CHECK: OpStore [[dst_3]] [[word_3]] Aligned 2

typedef struct {
  int a;
  char b[5];
} T;

kernel void foo(global T *data, uint i, uint j, uint k) {
  global T *src = data + i;
  global T *dst = data + j;
  ulong w = *(global ulong *)&src[k];
  ushort s = *(global ushort *)&src[k].b[2];
  *(global ulong *)&dst[k] = w;
  *(global ushort *)&dst[k].b[2] = s;
}
