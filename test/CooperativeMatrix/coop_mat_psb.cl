// RUN: clspv %s -o %t.spv -physical-storage-buffers -arch=spirv64 -cl-std=CL2.0 -inline-entry-points -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis %t.spv -o %t.spvasm
// RUN: spirv-val %t.spv --target-env vulkan1.3
// RUN: FileCheck %s < %t.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// Cooperative matrix load/store through physical storage buffer pointers:
// Aligned (power of two, covering the pointee's largest scalar per
// VUID-StandaloneSpirv-PhysicalStorageBuffer64-06314) plus NonPrivatePointer.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpCapability PhysicalStorageBufferAddresses
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[facc:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[float]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}
// CHECK-DAG: [[psb:%[^ ]+]] = OpTypePointer PhysicalStorageBuffer [[float]]

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void psb_load_store(global float *src, global float *dst) {
  mat_acc_t m;
  m = coop_mat_load(src, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  coop_mat_store(dst, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}

// CHECK: [[src:%[0-9]+]] = OpConvertUToPtr [[psb]] {{%[0-9]+}}
// CHECK: [[dst:%[0-9]+]] = OpConvertUToPtr [[psb]] {{%[0-9]+}}
// CHECK: OpCooperativeMatrixLoadKHR [[facc]] [[src]] %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4
// CHECK: OpCooperativeMatrixStoreKHR [[dst]] {{%[0-9]+}} %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4
