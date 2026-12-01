// RUN: clspv %target -cl-std=CL2.0 -inline-entry-points %s -o %t.cl20.spv --show-producer-ir &> %t.cl20.ll
// RUN: spirv-val --target-env vulkan1.0 %t.cl20.spv
// RUN: FileCheck %s --implicit-check-not=addrspacecast --implicit-check-not="addrspace(4)" --implicit-check-not="ptr addrspace(1) null" --implicit-check-not="ptr addrspace(3) null" --implicit-check-not="ptr null" < %t.cl20.ll
//
// RUN: clspv %target -O0 -cl-std=CL2.0 -inline-entry-points %s -o %t.cl20.o0.spv --show-producer-ir &> %t.cl20.o0.ll
// RUN: spirv-val --target-env vulkan1.0 %t.cl20.o0.spv
// RUN: FileCheck %s --implicit-check-not=addrspacecast --implicit-check-not="addrspace(4)" --implicit-check-not="ptr addrspace(1) null" --implicit-check-not="ptr addrspace(3) null" --implicit-check-not="ptr null" < %t.cl20.o0.ll
//
// RUN: clspv %target -cl-std=CL3.0 --enable-feature-macros=__opencl_c_generic_address_space -inline-entry-points %s -o %t.cl30.spv --show-producer-ir &> %t.cl30.ll
// RUN: spirv-val --target-env vulkan1.0 %t.cl30.spv
// RUN: FileCheck %s --implicit-check-not=addrspacecast --implicit-check-not="addrspace(4)" --implicit-check-not="ptr addrspace(1) null" --implicit-check-not="ptr addrspace(3) null" --implicit-check-not="ptr null" < %t.cl30.ll
//
// RUN: clspv %target -O0 -cl-std=CL3.0 --enable-feature-macros=__opencl_c_generic_address_space -inline-entry-points %s -o %t.cl30.o0.spv --show-producer-ir &> %t.cl30.o0.ll
// RUN: spirv-val --target-env vulkan1.0 %t.cl30.o0.spv
// RUN: FileCheck %s --implicit-check-not=addrspacecast --implicit-check-not="addrspace(4)" --implicit-check-not="ptr addrspace(1) null" --implicit-check-not="ptr addrspace(3) null" --implicit-check-not="ptr null" < %t.cl30.o0.ll

// CHECK-LABEL: define spir_kernel void @k_unused(
// CHECK: ret void
//
// CHECK-LABEL: define spir_kernel void @k_structs(
// CHECK: %[[LD:[^ ]+]] = load float, ptr addrspace(3) %{{[0-9a-zA-Z_.]+}}, align 4
// CHECK: %[[ADD:[^ ]+]] = fadd float %[[LD]], 1.000000e+00
// CHECK: store float %[[ADD]], ptr addrspace(1) %{{[0-9a-zA-Z_.]+}}, align 4
// CHECK: store float %[[ADD]], ptr addrspace(1) %{{[0-9a-zA-Z_.]+}}, align 4
// CHECK: store float 2.000000e+00, ptr addrspace(1) %{{[0-9a-zA-Z_.]+}}, align 4
// CHECK: store float 3.000000e+00, ptr addrspace(1) %{{[0-9a-zA-Z_.]+}}, align 4
// CHECK: store float 4.000000e+00, ptr addrspace(1) %{{[0-9a-zA-Z_.]+}}, align 4
// CHECK: ret void

typedef struct {
  float *data;
} Data;

typedef struct {
  float *g;
  float *l;
  float *p;
} Mixed;

static Data make_data(float *p) {
  Data d = {p};
  return d;
}

static void set_data(Data *d, int i, float v) {
  d->data[i] = v;
}

kernel void k_unused(global float *out) {
  Data d = {out};
  (void)d;
}

kernel void k_structs(global float *ga, global float *gb, local float *la,
                      int cond, int n) {
  float priv = 1.0f;
  Mixed m = {ga, la, &priv};
  Data d = make_data(ga);
  set_data(&d, 0, m.l[0] + m.p[0]);
  Data arr[2] = {{ga}, {gb}};
  set_data(&arr[0], 1, m.g[0]);
  set_data(&arr[1], 0, 2.0f);
  Data dsel = cond ? make_data(ga) : make_data(gb);
  set_data(&dsel, 2, 3.0f);
  Data dnull = {0};
  for (int i = 0; i < n; ++i) {
    if (i == 2) {
      dnull.data = ga + i;
    }
  }
  if (dnull.data) {
    set_data(&dnull, 0, 4.0f);
  }
}
