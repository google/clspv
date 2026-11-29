// RUN: clspv %target -cl-std=CLC++ -inline-entry-points %s -o %t.spv --show-producer-ir &> %t.ll
// RUN: spirv-val --target-env vulkan1.0 %t.spv
// RUN: FileCheck %s --implicit-check-not=addrspacecast --implicit-check-not="addrspace(4)" --implicit-check-not="ptr addrspace(1) null" --implicit-check-not="ptr addrspace(3) null" --implicit-check-not="ptr null" < %t.ll
//
// RUN: clspv %target -O0 -cl-std=CLC++ -inline-entry-points %s -o %t.o0.spv --show-producer-ir &> %t.o0.ll
// RUN: spirv-val --target-env vulkan1.0 %t.o0.spv
// RUN: FileCheck %s --implicit-check-not=addrspacecast --implicit-check-not="addrspace(4)" --implicit-check-not="ptr addrspace(1) null" --implicit-check-not="ptr addrspace(3) null" --implicit-check-not="ptr null" < %t.o0.ll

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

struct Data {
  float *data;
  void set(int i, float v) { data[i] = v; }
};

struct Mixed {
  float *g;
  float *l;
  float *p;
};

static Data make_data(float *p) { return Data{p}; }

kernel void k_unused(global float *out) {
  Data d{out};
}

kernel void k_structs(global float *ga, global float *gb, local float *la,
                      int cond, int n) {
  float priv = 1.0f;
  Mixed m{ga, la, &priv};
  Data d = make_data(ga);
  d.set(0, m.l[0] + m.p[0]);
  Data arr[2] = {{ga}, {gb}};
  arr[0].set(1, m.g[0]);
  arr[1].set(0, 2.0f);
  Data dsel = cond ? make_data(ga) : make_data(gb);
  dsel.set(2, 3.0f);
  Data dnull{nullptr};
  for (int i = 0; i < n; ++i) {
    if (i == 2) {
      dnull.data = ga + i;
    }
  }
  if (dnull.data) {
    dnull.set(0, 4.0f);
  }
}
