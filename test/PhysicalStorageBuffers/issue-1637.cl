// RUN: clspv %s -o %t.spv --arch=spirv64 --physical-storage-buffers
// RUN: spirv-dis %t.spv -o %t.spvasm
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val %t.spv --target-env spv1.0

// CHECK-DAG: OpDecorate [[arr:%[a-zA-Z0-9_]+]] ArrayStride 1
// CHECK-DAG: OpDecorate [[ptr_arr:%[a-zA-Z0-9_]+]] ArrayStride 16
// CHECK-DAG: [[arr]] = OpTypeArray %uchar %uint_16
// CHECK-DAG: [[ptr_arr]] = OpTypePointer PhysicalStorageBuffer [[arr]]
// CHECK-DAG: [[ptr_uchar:%[a-zA-Z0-9_]+]] = OpTypePointer PhysicalStorageBuffer %uchar
// CHECK: [[base:%[a-zA-Z0-9_]+]] = OpConvertUToPtr [[ptr_arr]]
// CHECK: [[load_ptr:%[a-zA-Z0-9_]+]] = OpPtrAccessChain [[ptr_uchar]] [[base]]
// CHECK: [[val:%[a-zA-Z0-9_]+]] = OpLoad %uchar [[load_ptr]]
// CHECK: [[store_ptr:%[a-zA-Z0-9_]+]] = OpPtrAccessChain [[ptr_uchar]] [[base]]
// CHECK: OpStore [[store_ptr]] [[val]] Aligned 1

struct S12 {
    int a;
    char b[5];
    char c[7];
};

__kernel void test_kernel(__global void *buf, ulong gid, ulong lid)
{
    __global uchar *base = (__global uchar *)buf + (gid * 320);
    __global struct S12 *s_ptr = (__global struct S12 *)base + lid;
    struct S12 val = *s_ptr;

    __global struct S12 *w_ptr = (__global struct S12 *)buf + lid;
    __global uchar *w_byte = (__global uchar *)w_ptr + (gid * 320);
    *(__global uchar *)w_byte = val.b[0];
}
