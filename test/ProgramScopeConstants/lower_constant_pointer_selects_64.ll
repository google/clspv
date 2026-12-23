; RUN: clspv-opt %s -o %t.ll --passes=lower-constant-pointer-selects
; RUN: FileCheck %s < %t.ll

target datalayout = "e-p:64:64-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv64-unknown-vulkan"

@b = internal addrspace(2) constant [5 x i32] [i32 1, i32 2, i32 3, i32 4, i32 5], align 4

; On spirv64, chained i32 GEP indices sign-extend to i64 before adding so
; 2000000000 + 2000000000 does not wrap in 32-bit arithmetic.
define spir_kernel void @test_select_i32_index_on_spirv64(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2, i32 %dyn) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1 = getelementptr i32, ptr addrspace(2) %p0, i32 2000000000
  %p1 = select i1 %f1, ptr addrspace(2) %g1, ptr addrspace(2) %p0
  %g2 = getelementptr i32, ptr addrspace(2) %p1, i32 2000000000
  %p2 = select i1 %f2, ptr addrspace(2) %g2, ptr addrspace(2) %p1
  %g3 = getelementptr i32, ptr addrspace(2) %p2, i32 %dyn
  %p3 = select i1 %f1, ptr addrspace(2) %g3, ptr addrspace(2) %p2
  %v = load i32, ptr addrspace(2) %p3, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_i32_index_on_spirv64(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: add i32
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[O1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i64 2000000000, i64 0
; CHECK: [[O2:%[a-zA-Z0-9_.]+]] = add i64 [[O1]], 2000000000
; CHECK: [[O3:%[a-zA-Z0-9_.]+]] = select i1 %f2, i64 [[O2]], i64 [[O1]]
; CHECK: [[EXT:%[a-zA-Z0-9_.]+]] = sext i32 %dyn to i64
; CHECK: [[O4:%[a-zA-Z0-9_.]+]] = add i64 [[O3]], [[EXT]]
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f1, i64 [[O4]], i64 [[O3]]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: add i32
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i64 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i64 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: add i32
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void
