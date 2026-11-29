// RUN: clspv %target %s -module-constants-in-storage-buffer -o %t.spv
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s --check-prefix=SB < %t.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.spv
//
// RUN: clspv -arch=spirv64 -physical-storage-buffers -module-constants-in-storage-buffer %s -o %t.psb.spv
// RUN: spirv-dis -o %t.psb.spvasm %t.psb.spv
// RUN: FileCheck %s --check-prefix=PSB < %t.psb.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.psb.spv

static constant int b[5] = {1, 2, 3, 4, 5};

__attribute__((noinline)) static int foo(constant int *p, size_t x) {
  return p[x];
}

kernel void test(global int *out, constant int *other, int x) {
  size_t gid = get_global_id(0);
  out[gid] = foo(x > 5 ? other : b, gid);
}

// SB: OpSelect %_ptr_StorageBuffer_uint
// SB: OpFunctionCall %uint

// PSB: OpSelect %_ptr_PhysicalStorageBuffer_uint
// PSB: OpFunctionCall %uint
