; RUN: clspv-opt %s -o %t.ll --passes=simplify-pointer-bitcast
; RUN: FileCheck %s < %t.ll
; RUN: clspv-opt %s -o %t.replace.ll --passes=simplify-pointer-bitcast,replace-pointer-bitcast
; RUN: FileCheck %s --check-prefix=REPLACE < %t.replace.ll

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@b = internal addrspace(2) constant [5 x i32] [i32 1, i32 2, i32 3, i32 4, i32 5], align 4
@b1 = internal addrspace(2) constant [1 x i32] [i32 1], align 4
@b64 = internal addrspace(2) constant [5 x i64] [i64 1, i64 2, i64 3, i64 4, i64 5], align 8
@b64_1 = internal addrspace(2) constant [1 x i64] [i64 1], align 8

define spir_func i32 @foo(ptr addrspace(2) %p, i32 %x) {
entry:
  %gep = getelementptr i32, ptr addrspace(2) %p, i32 %x
  %ld = load i32, ptr addrspace(2) %gep, align 4
  ret i32 %ld
}

define spir_kernel void @test_select_arg(ptr addrspace(1) %out, ptr addrspace(2) %other, i1 %cmp, i32 %x) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %other.elem = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
  %sel = select i1 %cmp, ptr addrspace(2) %other.elem, ptr addrspace(2) @b
  %v = call spir_func i32 @foo(ptr addrspace(2) %sel, i32 %x)
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_arg
; CHECK: [[OTHER:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: [[BGEP:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: [[SEL:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) [[OTHER]], ptr addrspace(2) [[BGEP]]
; CHECK: call spir_func i32 @foo(ptr addrspace(2) [[SEL]], i32 %x)

define spir_kernel void @test_select_null(ptr addrspace(1) %out, i1 %cmp, i32 %x) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) null, ptr addrspace(2) @b
  %v = call spir_func i32 @foo(ptr addrspace(2) %sel, i32 %x)
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_null
; CHECK: [[BGEP2:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: [[SEL2:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) null, ptr addrspace(2) [[BGEP2]]
; CHECK: call spir_func i32 @foo(ptr addrspace(2) [[SEL2]], i32 %x)

define spir_kernel void @test_phi_null(ptr addrspace(1) %out, i1 %cmp, i32 %x) {
entry:
  br i1 %cmp, label %then, label %merge

then:
  %b.gep = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ null, %entry ], [ %b.gep, %then ]
  %v = call spir_func i32 @foo(ptr addrspace(2) %p, i32 %x)
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_null
; CHECK: then:
; CHECK: [[BGEP3:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: merge:
; CHECK: [[PHI:%[a-zA-Z0-9_.]+]] = phi ptr addrspace(2) [ null, %entry ], [ [[BGEP3]], %then ]
; CHECK: call spir_func i32 @foo(ptr addrspace(2) [[PHI]], i32 %x)

define spir_kernel void @test_select_unsized_resource(ptr addrspace(1) %out, i1 %cmp, i32 %x) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %sel = select i1 %cmp, ptr addrspace(2) %res, ptr addrspace(2) @b
  %v = call spir_func i32 @foo(ptr addrspace(2) %sel, i32 %x)
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_unsized_resource
; CHECK: [[RES_GEP:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: [[B_GEP:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: [[SEL_U:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) [[RES_GEP]], ptr addrspace(2) [[B_GEP]]
; CHECK: call spir_func i32 @foo(ptr addrspace(2) [[SEL_U]], i32 %x)

define spir_kernel void @test_select_same_unsized_resource(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res0 = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %res1 = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 2, i32 0, i32 2, i32 2, i32 0, { [0 x i32] } zeroinitializer)
  %sel = select i1 %cmp, ptr addrspace(2) %res0, ptr addrspace(2) %res1
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_same_unsized_resource
; CHECK: [[RES0_GEP:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res0, i32 0, i32 0, i32 0
; CHECK: [[RES1_GEP:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res1, i32 0, i32 0, i32 0
; CHECK: [[SEL_SU:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) [[RES0_GEP]], ptr addrspace(2) [[RES1_GEP]]
; CHECK: load i32, ptr addrspace(2) [[SEL_SU]], align 4

define spir_kernel void @test_phi_unsized_resource(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %res.gep = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0
  br i1 %cmp, label %then, label %merge

then:
  %b.gep = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ %b.gep, %then ], [ %res.gep, %entry ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_unsized_resource
; CHECK: [[RES_PHI_GEP:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: then:
; CHECK: [[B_PHI_GEP:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: merge:
; CHECK: [[PHI_U:%[a-zA-Z0-9_.]+]] = phi ptr addrspace(2) [ [[B_PHI_GEP]], %then ], [ [[RES_PHI_GEP]], %entry ]
; CHECK-NEXT: %v = load i32, ptr addrspace(2) [[PHI_U]], align 4

define spir_kernel void @test_phi_unsized_resource_reversed(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %res.gep = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0
  br i1 %cmp, label %then, label %merge

then:
  %b.gep = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ %res.gep, %entry ], [ %b.gep, %then ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_unsized_resource_reversed
; CHECK: [[RES_PHI_R:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: then:
; CHECK: [[B_PHI_R:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: merge:
; CHECK: [[PHI_UR:%[a-zA-Z0-9_.]+]] = phi ptr addrspace(2) [ [[RES_PHI_R]], %entry ], [ [[B_PHI_R]], %then ]
; CHECK-NEXT: %v = load i32, ptr addrspace(2) [[PHI_UR]], align 4

define spir_kernel void @test_phi_wrapper_users_ty(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %b1.gep = getelementptr [1 x i32], ptr addrspace(2) @b1, i32 0
  br i1 %cmp, label %then, label %merge

then:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %elem = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ %b1.gep, %entry ], [ %elem, %then ]
  %gep = getelementptr [1 x i32], ptr addrspace(2) %p, i32 0, i32 0
  %v = load i32, ptr addrspace(2) %gep, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_wrapper_users_ty
; CHECK: [[B1_PHI:%[a-zA-Z0-9_.]+]] = getelementptr [1 x i32], ptr addrspace(2) @b1, i32 0, i32 0
; CHECK: then:
; CHECK: [[ELEM_PHI:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: merge:
; CHECK: [[PHI_W:%[a-zA-Z0-9_.]+]] = phi ptr addrspace(2) [ [[B1_PHI]], %entry ], [ [[ELEM_PHI]], %then ]
; CHECK-NEXT: [[GEP_W:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) [[PHI_W]], i32 0
; CHECK-NEXT: load i32, ptr addrspace(2) [[GEP_W]], align 4

define spir_kernel void @test_phi_unsized_users_ty(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %res.gep = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0
  br i1 %cmp, label %then, label %merge

then:
  %b.elem = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ %res.gep, %entry ], [ %b.elem, %then ]
  %gep = getelementptr { [0 x i32] }, ptr addrspace(2) %p, i32 0, i32 0, i32 0
  %v = load i32, ptr addrspace(2) %gep, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_unsized_users_ty
; CHECK: [[RES_PHI_UT:%[a-zA-Z0-9_.]+]] = getelementptr { [0 x i32] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: then:
; CHECK: [[B_ELEM_UT:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: merge:
; CHECK: [[PHI_UT:%[a-zA-Z0-9_.]+]] = phi ptr addrspace(2) [ [[RES_PHI_UT]], %entry ], [ [[B_ELEM_UT]], %then ]
; CHECK-NEXT: [[GEP_UT:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) [[PHI_UT]], i32 0
; CHECK-NEXT: load i32, ptr addrspace(2) [[GEP_UT]], align 4

define spir_kernel void @test_select_1elem_array(ptr addrspace(1) %out, i1 %cmp, i32 %x) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) @b1, ptr addrspace(2) @b
  %v = call spir_func i32 @foo(ptr addrspace(2) %sel, i32 %x)
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_1elem_array
; CHECK: [[B1_GEP:%[a-zA-Z0-9_.]+]] = getelementptr [1 x i32], ptr addrspace(2) @b1, i32 0, i32 0
; CHECK: [[B_GEP2:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 0
; CHECK: [[SEL_1E:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) [[B1_GEP]], ptr addrspace(2) [[B_GEP2]]
; CHECK: call spir_func i32 @foo(ptr addrspace(2) [[SEL_1E]], i32 %x)

define spir_kernel void @test_select_unsized_i8_load_i32(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res0 = call ptr addrspace(2) @_Z14clspv.resource.2(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i8] } zeroinitializer)
  %res1 = call ptr addrspace(2) @_Z14clspv.resource.2(i32 0, i32 2, i32 0, i32 2, i32 2, i32 0, { [0 x i8] } zeroinitializer)
  %g0 = getelementptr { [0 x i8] }, ptr addrspace(2) %res0, i32 0
  %g1 = getelementptr { [0 x i8] }, ptr addrspace(2) %res1, i32 0
  %sel = select i1 %cmp, ptr addrspace(2) %g0, ptr addrspace(2) %g1
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_unsized_i8_load_i32
; CHECK: %g0 = getelementptr { [0 x i8] }, ptr addrspace(2) %res0, i32 0
; CHECK: %g1 = getelementptr { [0 x i8] }, ptr addrspace(2) %res1, i32 0
; CHECK: %sel = select i1 %cmp, ptr addrspace(2) %g0, ptr addrspace(2) %g1
; CHECK: load i32, ptr addrspace(2) %sel, align 4
; REPLACE-LABEL: @test_select_unsized_i8_load_i32
; REPLACE: %sel = select i1 %cmp, ptr addrspace(2) %g0, ptr addrspace(2) %g1
; REPLACE: load i8, ptr addrspace(2)

define spir_kernel void @test_phi_unsized_i8_load_i32(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res0 = call ptr addrspace(2) @_Z14clspv.resource.2(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i8] } zeroinitializer)
  %g0 = getelementptr { [0 x i8] }, ptr addrspace(2) %res0, i32 0
  br i1 %cmp, label %then, label %merge

then:
  %res1 = call ptr addrspace(2) @_Z14clspv.resource.2(i32 0, i32 2, i32 0, i32 2, i32 2, i32 0, { [0 x i8] } zeroinitializer)
  %g1 = getelementptr { [0 x i8] }, ptr addrspace(2) %res1, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ %g0, %entry ], [ %g1, %then ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_unsized_i8_load_i32
; CHECK: %g0 = getelementptr { [0 x i8] }, ptr addrspace(2) %res0, i32 0
; CHECK: then:
; CHECK: %g1 = getelementptr { [0 x i8] }, ptr addrspace(2) %res1, i32 0
; CHECK: merge:
; CHECK: %p = phi ptr addrspace(2) [ %g0, %entry ], [ %g1, %then ]
; CHECK: load i32, ptr addrspace(2) %p, align 4
; REPLACE-LABEL: @test_phi_unsized_i8_load_i32
; REPLACE: %p = phi ptr addrspace(2) [ %g0, %entry ], [ %g1, %then ]
; REPLACE: load i8, ptr addrspace(2)

define spir_kernel void @test_select_i64_load_i32(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.3(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i64] } zeroinitializer)
  %g64 = getelementptr { [0 x i64] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
  %sel = select i1 %cmp, ptr addrspace(2) %g64, ptr addrspace(2) @b64
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_i64_load_i32
; CHECK: %g64 = getelementptr { [0 x i64] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: [[B64_GEP:%[a-zA-Z0-9_.]+]] = getelementptr [5 x i64], ptr addrspace(2) @b64, i32 0, i32 0
; CHECK: [[SEL_64:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) %g64, ptr addrspace(2) [[B64_GEP]]
; CHECK: load i32, ptr addrspace(2) [[SEL_64]], align 4
; REPLACE-LABEL: @test_select_i64_load_i32
; REPLACE: load i64, ptr addrspace(2)

define spir_kernel void @test_select_i64_null_load_i32(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res = call ptr addrspace(1) @_Z14clspv.resource.4(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i64] } zeroinitializer)
  %g64 = getelementptr { [0 x i64] }, ptr addrspace(1) %res, i32 0, i32 0, i32 0
  %sel = select i1 %cmp, ptr addrspace(1) null, ptr addrspace(1) %g64
  %v = load i32, ptr addrspace(1) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_i64_null_load_i32
; CHECK: %g64 = getelementptr { [0 x i64] }, ptr addrspace(1) %res, i32 0, i32 0, i32 0
; CHECK: %sel = select i1 %cmp, ptr addrspace(1) null, ptr addrspace(1) %g64
; CHECK: load i32, ptr addrspace(1) %sel, align 4
; REPLACE-LABEL: @test_select_i64_null_load_i32
; REPLACE: %sel = select i1 %cmp, ptr addrspace(1) null, ptr addrspace(1) %g64
; REPLACE: load i64, ptr addrspace(1)

define spir_kernel void @test_select_1elem_i64_load_i32(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res = call ptr addrspace(2) @_Z14clspv.resource.3(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i64] } zeroinitializer)
  %g64 = getelementptr { [0 x i64] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
  %sel = select i1 %cmp, ptr addrspace(2) %g64, ptr addrspace(2) @b64_1
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_select_1elem_i64_load_i32
; CHECK: %g64 = getelementptr { [0 x i64] }, ptr addrspace(2) %res, i32 0, i32 0, i32 0
; CHECK: [[B64_1_GEP:%[a-zA-Z0-9_.]+]] = getelementptr [1 x i64], ptr addrspace(2) @b64_1, i32 0, i32 0
; CHECK: [[SEL_64_1:%[a-zA-Z0-9_.]+]] = select i1 %cmp, ptr addrspace(2) %g64, ptr addrspace(2) [[B64_1_GEP]]
; CHECK: load i32, ptr addrspace(2) [[SEL_64_1]], align 4
; REPLACE-LABEL: @test_select_1elem_i64_load_i32
; REPLACE: load i64, ptr addrspace(2)

define spir_kernel void @test_phi_unsized_i32_load_float(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %res0 = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 1, i32 0, i32 1, i32 1, i32 0, { [0 x i32] } zeroinitializer)
  %g0 = getelementptr { [0 x i32] }, ptr addrspace(2) %res0, i32 0
  br i1 %cmp, label %then, label %merge

then:
  %res1 = call ptr addrspace(2) @_Z14clspv.resource.1(i32 0, i32 2, i32 0, i32 2, i32 2, i32 0, { [0 x i32] } zeroinitializer)
  %g1 = getelementptr { [0 x i32] }, ptr addrspace(2) %res1, i32 0
  br label %merge

merge:
  %p = phi ptr addrspace(2) [ %g0, %entry ], [ %g1, %then ]
  %v = load float, ptr addrspace(2) %p, align 4
  store float %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: @test_phi_unsized_i32_load_float
; CHECK: %g0 = getelementptr { [0 x i32] }, ptr addrspace(2) %res0, i32 0
; CHECK: then:
; CHECK: %g1 = getelementptr { [0 x i32] }, ptr addrspace(2) %res1, i32 0
; CHECK: merge:
; CHECK: %p = phi ptr addrspace(2) [ %g0, %entry ], [ %g1, %then ]
; CHECK: load float, ptr addrspace(2) %p, align 4
; REPLACE-LABEL: @test_phi_unsized_i32_load_float
; REPLACE: %p = phi ptr addrspace(2) [ %g0, %entry ], [ %g1, %then ]
; REPLACE: load i32, ptr addrspace(2)
; REPLACE: bitcast i32 {{.*}} to float

declare ptr addrspace(2) @_Z14clspv.resource.1(i32, i32, i32, i32, i32, i32, { [0 x i32] })
declare ptr addrspace(2) @_Z14clspv.resource.2(i32, i32, i32, i32, i32, i32, { [0 x i8] })
declare ptr addrspace(2) @_Z14clspv.resource.3(i32, i32, i32, i32, i32, i32, { [0 x i64] })
declare ptr addrspace(1) @_Z14clspv.resource.4(i32, i32, i32, i32, i32, i32, { [0 x i64] })
