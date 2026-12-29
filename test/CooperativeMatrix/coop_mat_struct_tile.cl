// RUN: clspv %target %s -cl-std=CL2.0 -inline-entry-points -o %t.spv -vulkan-memory-model --spv-version=1.6
// RUN: spirv-dis -o %t2.spvasm %t.spv
// RUN: spirv-val --target-env vulkan1.3 %t.spv
// RUN: FileCheck %s < %t2.spvasm

#pragma OPENCL EXTENSION cl_khr_cooperative_matrix : enable

// A tile nested in a struct folds to an aggregate-typed pointer; the load
// and store must decay through the struct field and array to a scalar
// pointer (one zero index per layer).

// CHECK-DAG: [[float:%[^ ]+]] = OpTypeFloat 32
// CHECK-DAG: [[fptr:%[^ ]+]] = OpTypePointer Workgroup [[float]]
// CHECK: OpCooperativeMatrixLoadKHR [[facc:%[^ ]+]] {{%[0-9]+}} %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4
// CHECK: OpCooperativeMatrixStoreKHR {{%[0-9]+}} {{%[0-9]+}} %uint_0 %uint_16 {{Aligned[|]NonPrivatePointer}} 4

typedef float __attribute__((coop_mat(memory_scope_sub_group, 16, 16,
                                      CLK_COOPERATIVE_MATRIX_ACCUMULATOR))) mat_acc_t;

typedef struct {
  float tile[256];
  int meta;
} smem_t;

kernel void struct_tile(global int *out) {
  __local smem_t smem;
  mat_acc_t m;
  m = coop_mat_load(smem.tile, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
  out[0] = smem.meta;
  coop_mat_store(smem.tile, m, CLK_COOPERATIVE_MATRIX_LAYOUT_ROW_MAJOR, 16);
}
