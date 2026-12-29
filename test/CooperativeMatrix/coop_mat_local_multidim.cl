// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// A __local array decays to its element type with one zero index per array
// layer.

// CHECK-DAG: OpCapability CooperativeMatrixKHR{{$}}
// CHECK-DAG: OpCapability VulkanMemoryModel{{$}}
// CHECK-DAG: OpExtension "SPV_KHR_cooperative_matrix"

// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[facc_ty:%[^ ]+]] = OpTypeCooperativeMatrixKHR [[float]] {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}} {{%[^ ]+}}

// CHECK: OpAccessChain {{.*}} {{%[^ ]+}} %uint_0 %uint_0
// CHECK: OpCooperativeMatrixLoadKHR [[facc_ty]]
// CHECK: OpCooperativeMatrixStoreKHR

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

kernel void multidim_local(global float *dst_buf) {
  __local float tile[16][16];
  size_t lid = get_local_id(0);
  tile[lid][lid] = 1.0f;
  barrier(CLK_LOCAL_MEM_FENCE);

  mat_acc_t m;
  m = coop_mat_load(&tile[0][0], m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);

  coop_mat_store(dst_buf, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
