// RUN: clspv %target %s -long-vector -o %t.spv -int8
// RUN: spirv-dis -o %t.spvasm %t.spv
// RUN: FileCheck %s < %t.spvasm
// RUN: spirv-val --target-env vulkan1.0 %t.spv

typedef struct S {
  char a;
  char b;
  char2 c;
  char3 d;
  char4 e;
  char8 f;
  char g[4];
} S;

kernel void foo(global S* data) {
  unsigned gid = get_global_id(0);
  data[gid].a = 0;
  data[gid].b = 0;
  data[gid].c = (char2)0;
  data[gid].d = (char3)0;
  data[gid].e = (char4)0;
  data[gid].f = (char8)0;
  data[gid].g[0] = 0;
  data[gid].g[1] = 0;
  data[gid].g[2] = 0;
  data[gid].g[3] = 0;
}

// CHECK: OpCapability Int8
// CHECK: OpDecorate [[rta:%[a-zA-Z0-9_]+]] ArrayStride 2
// CHECK: OpMemberDecorate [[block:%[a-zA-Z0-9_]+]] 0 Offset 0
// CHECK: OpDecorate [[block]] Block
// CHECK: OpDecorate [[var:%[a-zA-Z0-9_]+]] DescriptorSet
// CHECK: [[uint:%[a-zA-Z0-9_]+]] = OpTypeInt 32 0
// CHECK: [[char:%[a-zA-Z0-9_]+]] = OpTypeInt 8 0
// CHECK: [[char2:%[a-zA-Z0-9_]+]] = OpTypeVector [[char]] 2
// CHECK: [[rta]] = OpTypeRuntimeArray [[char2]]
// CHECK: [[block]] = OpTypeStruct [[rta]]
// CHECK: [[ptr:%[a-zA-Z0-9_]+]] = OpTypePointer StorageBuffer [[block]]
// CHECK: [[var]] = OpVariable [[ptr]] StorageBuffer
