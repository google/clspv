; RUN: clspv-opt %s -o %t.ll --passes=lower-constant-pointer-selects
; RUN: FileCheck %s --check-prefix=CHECK < %t.ll
;
; RUN: clspv-opt %s -module-constants-in-storage-buffer -o %t.sb.ll --passes=lower-constant-pointer-selects
; RUN: FileCheck %s --check-prefix=SB < %t.sb.ll
;
; RUN: clspv-opt %s -constant-args-ubo -o %t.ubo.ll --passes=lower-constant-pointer-selects
; RUN: FileCheck %s --check-prefix=UBO < %t.ubo.ll
;
; RUN: clspv-opt %s -module-constants-in-storage-buffer -constant-args-ubo -o %t.sbubo.ll --passes=lower-constant-pointer-selects
; RUN: FileCheck %s --check-prefix=MODSB_UBO < %t.sbubo.ll

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@b = internal addrspace(2) constant [5 x i32] [i32 1, i32 2, i32 3, i32 4, i32 5], align 4
@c = internal addrspace(2) constant [3 x i32] [i32 6, i32 7, i32 8], align 4
@s_mixed = internal addrspace(2) constant { i32, float, i32 } { i32 10, float 1.500000e+00, i32 20 }, align 4
@s_arr = internal addrspace(2) constant [4 x { i32, float, i32 }] [
  { i32, float, i32 } { i32 1, float 1.000000e+00, i32 2 },
  { i32, float, i32 } { i32 3, float 2.000000e+00, i32 4 },
  { i32, float, i32 } { i32 5, float 3.000000e+00, i32 6 },
  { i32, float, i32 } { i32 7, float 4.000000e+00, i32 8 }
], align 4
@s_arr_nested = internal addrspace(2) constant [4 x { i32, [2 x i32] }] zeroinitializer, align 4
@s_pair_arr = internal addrspace(2) constant [4 x { i32, float }] zeroinitializer, align 4
@s_arr_member = internal addrspace(2) constant { float, [64 x i32] } zeroinitializer, align 4
@k_scalar = internal addrspace(2) constant i32 42, align 4

declare void @llvm.memcpy.p1.p2.i32(ptr addrspace(1) noalias nocapture writeonly, ptr addrspace(2) noalias nocapture readonly, i32, i1 immarg)
declare void @llvm.memmove.p1.p2.i32(ptr addrspace(1) nocapture writeonly, ptr addrspace(2) nocapture readonly, i32, i1 immarg)
declare ptr addrspace(2) @llvm.launder.invariant.group.p2(ptr addrspace(2))

; Helper returning a module constant should be inlined when feeding a select,
; and removed once dead.
define internal spir_func ptr addrspace(2) @get_b(i32 %i) {
entry:
  %gep = getelementptr inbounds [5 x i32], ptr addrspace(2) @b, i32 0, i32 %i
  ret ptr addrspace(2) %gep
}

; CHECK-NOT: define {{.*}} @get_b
; SB: define internal spir_func ptr addrspace(2) @get_b

; Select with null arm avoids dereferencing null.
define spir_kernel void @test_select_null(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) null
  %ld = load i32, ptr addrspace(2) %sel, align 4
  store i32 %ld, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_null(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2) null
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2) null
; CHECK: phi i32 [ %{{.*}}, %{{.*}} ], [ undef, %{{.*}} ]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2) null
; CHECK: ret void
; SB-LABEL: define spir_kernel void @test_select_null(
; SB: select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) null
; MODSB_UBO-LABEL: define spir_kernel void @test_select_null(
; MODSB_UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; MODSB_UBO-NOT: load i32, ptr addrspace(2) null
; MODSB_UBO: load i32, ptr addrspace(2) @b
; MODSB_UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; MODSB_UBO-NOT: load i32, ptr addrspace(2) null
; MODSB_UBO: ret void

; Memcpy from select with null arm skips copying on the null branch.
define spir_kernel void @test_memcpy_null(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) null
  call void @llvm.memcpy.p1.p2.i32(ptr addrspace(1) %out, ptr addrspace(2) %sel, i32 8, i1 false)
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_memcpy_null(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: llvm.memcpy{{.*}}ptr addrspace(2) null
; CHECK: call void @llvm.memcpy.p1.p2.i32(ptr addrspace(1) %out, ptr addrspace(2) @b, i32 8, i1 false)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: llvm.memcpy{{.*}}ptr addrspace(2) null
; CHECK: ret void

; Memmove from select with null arm skips copying on the null branch.
define spir_kernel void @test_memmove_null(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) null
  call void @llvm.memmove.p1.p2.i32(ptr addrspace(1) %out, ptr addrspace(2) %sel, i32 8, i1 false)
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_memmove_null(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: llvm.memmove{{.*}}ptr addrspace(2) null
; CHECK: call void @llvm.memmove.p1.p2.i32(ptr addrspace(1) %out, ptr addrspace(2) @b, i32 8, i1 false)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: llvm.memmove{{.*}}ptr addrspace(2) null
; CHECK: ret void

; Select with multiple load consumers splits each consumer cleanly.
define spir_kernel void @test_select_multi_consumer(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %v0 = load i32, ptr addrspace(2) %sel, align 4
  %g1 = getelementptr i32, ptr addrspace(2) %sel, i32 1
  %v1 = load i32, ptr addrspace(2) %g1, align 4
  %sum = add i32 %v0, %v1
  store i32 %sum, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_multi_consumer(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @b
; CHECK: load i32, ptr addrspace(2) %arg
; CHECK: [[G_B:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 1
; CHECK-NEXT: load i32, ptr addrspace(2) [[G_B]], align 4
; CHECK: [[G_ARG:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 1
; CHECK-NEXT: load i32, ptr addrspace(2) [[G_ARG]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Constant, undef, and identical-operand selects fold directly without branching.
define spir_kernel void @test_trivial_selects(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp) {
entry:
  %s1 = select i1 true, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %s2 = select i1 undef, ptr addrspace(2) null, ptr addrspace(2) @b
  %s3 = select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) @b
  %v1 = load i32, ptr addrspace(2) %s1, align 4
  %v2 = load i32, ptr addrspace(2) %s2, align 4
  %v3 = load i32, ptr addrspace(2) %s3, align 4
  %sum0 = add i32 %v1, %v2
  %sum = add i32 %sum0, %v3
  store i32 %sum, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_trivial_selects(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: br i1
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NEXT: load i32, ptr addrspace(2) @b
; CHECK-NEXT: load i32, ptr addrspace(2) @b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: br i1
; CHECK: ret void

; 2-way PHI with branch-local GEPs (including dynamic branch-local index).
define spir_kernel void @test_phi_branch_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp, i32 %x) {
entry:
  br i1 %cmp, label %then, label %else
then:
  %idx = add i32 %x, 1
  %g1 = getelementptr inbounds i32, ptr addrspace(2) %arg, i32 %idx
  br label %merge
else:
  %g2 = getelementptr inbounds [5 x i32], ptr addrspace(2) @b, i32 0, i32 2
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %g1, %then ], [ %g2, %else ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_branch_gep(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr inbounds
; CHECK: %idx.phi = phi i32 [ %idx, %then ], [ 0, %else ]
; CHECK: %p.cond = phi i1 [ true, %then ], [ false, %else ]
; CHECK: getelementptr i32, ptr addrspace(2) %arg, i32 %idx.phi
; CHECK: getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 2
; CHECK: phi i32
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr inbounds
; CHECK: ret void

; 3-way PHI lowered via i32 tag PHI and 3 branch loads.
define spir_kernel void @test_phi_3way(ptr addrspace(1) %out, ptr addrspace(2) %arg, i32 %sel) {
entry:
  switch i32 %sel, label %dflt [
    i32 0, label %c0
    i32 1, label %c1
  ]
c0:
  br label %merge
c1:
  br label %merge
dflt:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %arg, %c0 ], [ @b, %c1 ], [ @c, %dflt ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_3way(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: %p.tag = phi i32 [ 0, %c0 ], [ 1, %c1 ], [ 2, %dflt ]
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @c
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) %arg
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; 4-way PHI with duplicated incoming value deduplicates tags and emits 3 loads.
define spir_kernel void @test_phi_nway_duplicate(ptr addrspace(1) %out, ptr addrspace(2) %arg, i32 %sel) {
entry:
  switch i32 %sel, label %dflt [
    i32 0, label %c0
    i32 1, label %c1
    i32 2, label %c2
  ]
c0:
  br label %merge
c1:
  br label %merge
c2:
  br label %merge
dflt:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %arg, %c0 ], [ @b, %c1 ], [ @b, %c2 ], [ @c, %dflt ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_nway_duplicate(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: %p.tag = phi i32 [ 0, %c0 ], [ 1, %c1 ], [ 1, %c2 ], [ 2, %dflt ]
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @c
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) %arg
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Branch-local inttoptr PHI (PhysicalStorageBuffers sinking).
define spir_kernel void @test_phi_branch_inttoptr(ptr addrspace(1) %out, i64 %addr, i1 %cmp) {
entry:
  br i1 %cmp, label %then, label %else
then:
  %addr2 = add i64 %addr, 4
  %p1 = inttoptr i64 %addr2 to ptr addrspace(2)
  br label %merge
else:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %p1, %then ], [ @b, %else ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_branch_inttoptr(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: %addr2.phi = phi i64 [ %addr2, %then ], [ 0, %else ]
; CHECK: %p.cond = phi i1 [ true, %then ], [ false, %else ]
; CHECK: %p1.sink = inttoptr i64 %addr2.phi to ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %p1.sink
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Branch-local select feeding a PHI (as produced by nested if/else at -O0).
define spir_kernel void @test_phi_branch_select(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c1, i1 %c2) {
entry:
  br i1 %c1, label %then, label %else
then:
  %inner = select i1 %c2, ptr addrspace(2) %arg, ptr addrspace(2) @b
  br label %merge
else:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %inner, %then ], [ @c, %else ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_branch_select(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-DAG: load i32, ptr addrspace(2) @c
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Select consuming a helper that returns a module constant.
define spir_kernel void @test_ret_helper(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp, i32 %i) {
entry:
  %ptr = call spir_func ptr addrspace(2) @get_b(i32 %i)
  %sel = select i1 %cmp, ptr addrspace(2) %arg, ptr addrspace(2) %ptr
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_ret_helper(
; CHECK-NOT: call spir_func ptr addrspace(2) @get_b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-DAG: getelementptr inbounds [5 x i32], ptr addrspace(2) @b, i32 0, i32 %i
; CHECK-NOT: call spir_func ptr addrspace(2) @get_b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Unsupported consumer leaves the PHI unmutated.
define spir_kernel void @test_unsupported_phi(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp) {
entry:
  br i1 %cmp, label %then, label %else
then:
  br label %merge
else:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %arg, %then ], [ @b, %else ]
  %i = ptrtoint ptr addrspace(2) %p to i32
  store i32 %i, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_unsupported_phi(
; CHECK: %p = phi ptr addrspace(2) [ %arg, %then ], [ @b, %else ]
; CHECK-NOT: select i1
; CHECK: ret void

; Select between two constant args: untouched by default, lowered under -constant-args-ubo
; (including combined with -module-constants-in-storage-buffer).
define spir_kernel void @test_two_args(ptr addrspace(1) %out, ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %cmp) {
entry:
  %sel = select i1 %cmp, ptr addrspace(2) %a1, ptr addrspace(2) %a2
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_two_args(
; CHECK: %sel = select i1 %cmp, ptr addrspace(2) %a1, ptr addrspace(2) %a2
; CHECK: ret void
; UBO-LABEL: define spir_kernel void @test_two_args(
; UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; UBO-DAG: load i32, ptr addrspace(2) %a1
; UBO-DAG: load i32, ptr addrspace(2) %a2
; UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; UBO: ret void
; MODSB_UBO-LABEL: define spir_kernel void @test_two_args(
; MODSB_UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; MODSB_UBO-DAG: load i32, ptr addrspace(2) %a1
; MODSB_UBO-DAG: load i32, ptr addrspace(2) %a2
; MODSB_UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; MODSB_UBO: ret void

; Acyclic PHI feeding a loop-carried PHI is left untouched.
define spir_kernel void @test_phi_into_loop_phi(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c, i32 %n) {
entry:
  br i1 %c, label %t, label %e
t:
  br label %m
e:
  br label %m
m:
  %outer = phi ptr addrspace(2) [ %arg, %t ], [ @b, %e ]
  br label %loop
loop:
  %i = phi i32 [ 0, %m ], [ %inext, %loop ]
  %lp = phi ptr addrspace(2) [ %outer, %m ], [ %gep, %loop ]
  %v = load i32, ptr addrspace(2) %lp, align 4
  %gep = getelementptr inbounds i32, ptr addrspace(2) %lp, i32 1
  %inext = add i32 %i, 1
  %done = icmp eq i32 %inext, %n
  br i1 %done, label %exit, label %loop
exit:
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_into_loop_phi(
; CHECK: %outer = phi ptr addrspace(2) [ %arg, %t ], [ @b, %e ]
; CHECK-NOT: select i1
; CHECK: ret void

; Mutually recursive helpers are skipped instead of looping indefinitely.
define internal spir_func i32 @mutual_a(ptr addrspace(2) %p, i1 %c) {
  %s = select i1 %c, ptr addrspace(2) %p, ptr addrspace(2) @b
  %r = call spir_func i32 @mutual_b(ptr addrspace(2) %s, i1 %c)
  ret i32 %r
}
define internal spir_func i32 @mutual_b(ptr addrspace(2) %p, i1 %c) {
  %r = call spir_func i32 @mutual_a(ptr addrspace(2) %p, i1 %c)
  ret i32 %r
}
; CHECK-LABEL: define internal spir_func i32 @mutual_a(
; CHECK: call spir_func i32 @mutual_b(
; CHECK-LABEL: define internal spir_func i32 @mutual_b(
; CHECK: call spir_func i32 @mutual_a(

; Reverse-order acyclic PHI chain in a loop header lowers to a fixed point.
define spir_kernel void @test_phi_reverse_order_chain(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c) {
entry:
  br label %loop
loop:
  %prev = phi ptr addrspace(2) [ %arg, %entry ], [ %cur, %latch ]
  %cur = phi ptr addrspace(2) [ @b, %entry ], [ @c, %latch ]
  %v = load i32, ptr addrspace(2) %prev, align 4
  br label %latch
latch:
  br i1 %c, label %loop, label %exit
exit:
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_reverse_order_chain(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-DAG: load i32, ptr addrspace(2) @c
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Non-module-constant helper inlined into incompatible PHI branch, kept for select.
define internal spir_func ptr addrspace(2) @get_arg_phi(ptr addrspace(2) %p, i32 %i) {
entry:
  %gep = getelementptr inbounds i32, ptr addrspace(2) %p, i32 %i
  ret ptr addrspace(2) %gep
}
; CHECK-NOT: define {{.*}} @get_arg_phi

define internal spir_func ptr addrspace(2) @get_arg_sel(ptr addrspace(2) %p, i32 %i) {
entry:
  %gep = getelementptr inbounds i32, ptr addrspace(2) %p, i32 %i
  ret ptr addrspace(2) %gep
}
; CHECK: define internal spir_func ptr addrspace(2) @get_arg_sel

define spir_kernel void @test_phi_branch_call_nonconst(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp, i32 %i) {
entry:
  br i1 %cmp, label %then, label %else
then:
  %p1 = call spir_func ptr addrspace(2) @get_arg_phi(ptr addrspace(2) %arg, i32 %i)
  br label %merge
else:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %p1, %then ], [ @b, %else ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_branch_call_nonconst(
; CHECK-NOT: call spir_func ptr addrspace(2) @get_arg_phi
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %gep
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-NOT: call spir_func ptr addrspace(2) @get_arg_phi
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

define spir_kernel void @test_select_branch_call_nonconst(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp, i32 %i) {
entry:
  %p1 = call spir_func ptr addrspace(2) @get_arg_sel(ptr addrspace(2) %arg, i32 %i)
  %sel = select i1 %cmp, ptr addrspace(2) %p1, ptr addrspace(2) @b
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_branch_call_nonconst(
; CHECK: call spir_func ptr addrspace(2) @get_arg_sel(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Guarded branch-local inbounds GEP drops inbounds even when index dominates merge.
define spir_kernel void @test_phi_guarded_inbounds_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp, i32 %x) {
entry:
  br i1 %cmp, label %then, label %else
then:
  %g = getelementptr inbounds [5 x i32], ptr addrspace(2) @b, i32 0, i32 %x
  br label %merge
else:
  br label %merge
merge:
  %p = phi ptr addrspace(2) [ %g, %then ], [ %arg, %else ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_guarded_inbounds_gep(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr inbounds
; CHECK: getelementptr [5 x i32], ptr addrspace(2) @b, i32 0, i32 %x
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr inbounds
; CHECK: ret void

; Deep GEP chain (>6) off null avoids dereferencing null on the null arm.
define spir_kernel void @test_select_null_deep_gep(ptr addrspace(1) %out, i1 %cmp) {
entry:
  %g1 = getelementptr i32, ptr addrspace(2) null, i32 1
  %g2 = getelementptr i32, ptr addrspace(2) %g1, i32 1
  %g3 = getelementptr i32, ptr addrspace(2) %g2, i32 1
  %g4 = getelementptr i32, ptr addrspace(2) %g3, i32 1
  %g5 = getelementptr i32, ptr addrspace(2) %g4, i32 1
  %g6 = getelementptr i32, ptr addrspace(2) %g5, i32 1
  %g7 = getelementptr i32, ptr addrspace(2) %g6, i32 1
  %sel = select i1 %cmp, ptr addrspace(2) @b, ptr addrspace(2) %g7
  %ld = load i32, ptr addrspace(2) %sel, align 4
  store i32 %ld, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_null_deep_gep(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2) %g7
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2) %g7
; CHECK: phi i32 [ %{{.*}}, %{{.*}} ], [ undef, %{{.*}} ]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2) %g7
; CHECK: ret void

; Shared select + GEP offset chain collapses to 2 loads (not 2^N).
define spir_kernel void @test_select_shared_gep_chain(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2, i1 %f3, i1 %f4, i1 %f5, i1 %f6) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1 = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %f1, ptr addrspace(2) %g1, ptr addrspace(2) %p0
  %g2 = getelementptr i32, ptr addrspace(2) %p1, i32 1
  %p2 = select i1 %f2, ptr addrspace(2) %g2, ptr addrspace(2) %p1
  %g3 = getelementptr i32, ptr addrspace(2) %p2, i32 1
  %p3 = select i1 %f3, ptr addrspace(2) %g3, ptr addrspace(2) %p2
  %g4 = getelementptr i32, ptr addrspace(2) %p3, i32 1
  %p4 = select i1 %f4, ptr addrspace(2) %g4, ptr addrspace(2) %p3
  %g5 = getelementptr i32, ptr addrspace(2) %p4, i32 1
  %p5 = select i1 %f5, ptr addrspace(2) %g5, ptr addrspace(2) %p4
  %g6 = getelementptr i32, ptr addrspace(2) %p5, i32 1
  %p6 = select i1 %f6, ptr addrspace(2) %g6, ptr addrspace(2) %p5
  %v = load i32, ptr addrspace(2) %p6, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_shared_gep_chain(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[S1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 1, i32 0
; CHECK: [[A2:%[a-zA-Z0-9_.]+]] = add i32 [[S1]], 1
; CHECK: [[S2:%[a-zA-Z0-9_.]+]] = select i1 %f2, i32 [[A2]], i32 [[S1]]
; CHECK: [[A3:%[a-zA-Z0-9_.]+]] = add i32 [[S2]], 1
; CHECK: [[S3:%[a-zA-Z0-9_.]+]] = select i1 %f3, i32 [[A3]], i32 [[S2]]
; CHECK: [[A4:%[a-zA-Z0-9_.]+]] = add i32 [[S3]], 1
; CHECK: [[S4:%[a-zA-Z0-9_.]+]] = select i1 %f4, i32 [[A4]], i32 [[S3]]
; CHECK: [[A5:%[a-zA-Z0-9_.]+]] = add i32 [[S4]], 1
; CHECK: [[S5:%[a-zA-Z0-9_.]+]] = select i1 %f5, i32 [[A5]], i32 [[S4]]
; CHECK: [[A6:%[a-zA-Z0-9_.]+]] = add i32 [[S5]], 1
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f6, i32 [[A6]], i32 [[S5]]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Shared select DAG with 3 distinct bases dispatches once per base (3 loads).
define spir_kernel void @test_select_shared_dag(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1, i1 %c2, i1 %c3, i1 %c4) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %p1 = select i1 %c1, ptr addrspace(2) %p0, ptr addrspace(2) @c
  %p2 = select i1 %c2, ptr addrspace(2) %p1, ptr addrspace(2) %p0
  %p3 = select i1 %c3, ptr addrspace(2) %p2, ptr addrspace(2) %p1
  %p4 = select i1 %c4, ptr addrspace(2) %p3, ptr addrspace(2) %p2
  %v = load i32, ptr addrspace(2) %p4, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_shared_dag(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @c
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Multi-return helper returning mixed storage classes is inlined and lowered.
define internal spir_func ptr addrspace(2) @multi_ret_const(ptr addrspace(2) %other, i1 %c) noinline {
entry:
  br i1 %c, label %then, label %else
then:
  ret ptr addrspace(2) %other
else:
  ret ptr addrspace(2) @b
}
; CHECK-NOT: define {{.*}} @multi_ret_const

define spir_kernel void @test_multi_ret_const(ptr addrspace(1) %out, ptr addrspace(2) %other, i1 %c) {
entry:
  %p = call spir_func ptr addrspace(2) @multi_ret_const(ptr addrspace(2) %other, i1 %c)
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_multi_ret_const(
; CHECK-NOT: call spir_func ptr addrspace(2) @multi_ret_const
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %other
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-NOT: call spir_func ptr addrspace(2) @multi_ret_const
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Multi-return helper returning two args: kept by default, inlined under UBO.
define internal spir_func ptr addrspace(2) @multi_ret_args(ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c) noinline {
entry:
  br i1 %c, label %then, label %else
then:
  ret ptr addrspace(2) %a1
else:
  ret ptr addrspace(2) %a2
}
; CHECK: define internal spir_func ptr addrspace(2) @multi_ret_args
; UBO-NOT: define {{.*}} @multi_ret_args
; MODSB_UBO-NOT: define {{.*}} @multi_ret_args

define spir_kernel void @test_multi_ret_args(ptr addrspace(1) %out, ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c) {
entry:
  %p = call spir_func ptr addrspace(2) @multi_ret_args(ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c)
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_multi_ret_args(
; CHECK: call spir_func ptr addrspace(2) @multi_ret_args(
; CHECK: ret void
; UBO-LABEL: define spir_kernel void @test_multi_ret_args(
; UBO-NOT: call spir_func ptr addrspace(2) @multi_ret_args
; UBO-NOT: phi ptr addrspace(2)
; UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; UBO-DAG: load i32, ptr addrspace(2) %a1
; UBO-DAG: load i32, ptr addrspace(2) %a2
; UBO-NOT: call spir_func ptr addrspace(2) @multi_ret_args
; UBO-NOT: phi ptr addrspace(2)
; UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; UBO: ret void
; MODSB_UBO-LABEL: define spir_kernel void @test_multi_ret_args(
; MODSB_UBO-NOT: call spir_func ptr addrspace(2) @multi_ret_args
; MODSB_UBO-NOT: phi ptr addrspace(2)
; MODSB_UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; MODSB_UBO-DAG: load i32, ptr addrspace(2) %a1
; MODSB_UBO-DAG: load i32, ptr addrspace(2) %a2
; MODSB_UBO-NOT: call spir_func ptr addrspace(2) @multi_ret_args
; MODSB_UBO-NOT: phi ptr addrspace(2)
; MODSB_UBO-NOT: select i1 {{.*}} ptr addrspace(2)
; MODSB_UBO: ret void

; Call-site-sensitive provenance: mixed call to @pick is inlined, while an
; unrelated StorageBuffer-only call to @pick stays uninlined.
define internal spir_func ptr addrspace(2) @pick(ptr addrspace(2) %c1, ptr addrspace(2) %c2, i1 %c) noinline {
entry:
  %s = select i1 %c, ptr addrspace(2) %c1, ptr addrspace(2) %c2
  ret ptr addrspace(2) %s
}
; CHECK: define internal spir_func ptr addrspace(2) @pick

define spir_kernel void @test_pick_mixed(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c) {
entry:
  %p = call spir_func ptr addrspace(2) @pick(ptr addrspace(2) @b, ptr addrspace(2) %arg, i1 %c)
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_pick_mixed(
; CHECK-NOT: call spir_func ptr addrspace(2) @pick
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: call spir_func ptr addrspace(2) @pick
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

define spir_kernel void @test_pick_sb_only(ptr addrspace(1) %out, ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c) {
entry:
  %p = call spir_func ptr addrspace(2) @pick(ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c)
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_pick_sb_only(
; CHECK: call spir_func ptr addrspace(2) @pick(ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c)
; CHECK: ret void

; StorageBuffer-only PHI feeding an incompatible select stays intact, whereas
; sb_phi -> select -> mixed_phi still lowers.
define spir_kernel void @test_sb_phi_feeding_select(ptr addrspace(1) %out, ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c1, i1 %c2) {
entry:
  br i1 %c1, label %t, label %e
t:
  br label %m
e:
  br label %m
m:
  %sb_phi = phi ptr addrspace(2) [ %a1, %t ], [ %a2, %e ]
  %sel = select i1 %c2, ptr addrspace(2) %sb_phi, ptr addrspace(2) @b
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_sb_phi_feeding_select(
; CHECK: %sb_phi = phi ptr addrspace(2) [ %a1, %t ], [ %a2, %e ]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %sb_phi
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

define spir_kernel void @test_sb_phi_feeding_mixed_phi(ptr addrspace(1) %out, ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c1, i1 %c2, i1 %c3) {
entry:
  br i1 %c3, label %b1, label %e2
b1:
  br i1 %c1, label %t1, label %e1
t1:
  br label %m1
e1:
  br label %m1
m1:
  %sb_phi = phi ptr addrspace(2) [ %a1, %t1 ], [ %a2, %e1 ]
  %inner = select i1 %c2, ptr addrspace(2) %sb_phi, ptr addrspace(2) %a1
  br label %m2
e2:
  br label %m2
m2:
  %mixed = phi ptr addrspace(2) [ %inner, %m1 ], [ @b, %e2 ]
  %v = load i32, ptr addrspace(2) %mixed, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_sb_phi_feeding_mixed_phi(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}}@b
; CHECK-DAG: load i32, ptr addrspace(2) %inner.sink
; CHECK-DAG: load i32, ptr addrspace(2) @b
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}}@b
; CHECK: ret void

; Zero-index GEPs (both on a leaf and on an inner select) do not crash and
; lower cleanly.
define spir_kernel void @test_select_zero_index_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %g_leaf = getelementptr i32, ptr addrspace(2) %arg
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %g_leaf
  %g_sel = getelementptr i32, ptr addrspace(2) %p0
  %p1 = select i1 %c1, ptr addrspace(2) %g_sel, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_zero_index_gep(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) @b
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: load i32, ptr addrspace(2) %g_leaf
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Chained narrow (i8) GEP indices sign-extend to pointer index width (i32)
; before adding so 100 + 30 does not wrap to -126.
define spir_kernel void @test_select_narrow_gep_index(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2, i8 %dyn) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1 = getelementptr i32, ptr addrspace(2) %p0, i8 100
  %p1 = select i1 %f1, ptr addrspace(2) %g1, ptr addrspace(2) %p0
  %g2 = getelementptr i32, ptr addrspace(2) %p1, i8 30
  %p2 = select i1 %f2, ptr addrspace(2) %g2, ptr addrspace(2) %p1
  %g3 = getelementptr i32, ptr addrspace(2) %p2, i8 %dyn
  %p3 = select i1 %f1, ptr addrspace(2) %g3, ptr addrspace(2) %p2
  %v = load i32, ptr addrspace(2) %p3, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_narrow_gep_index(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: add i8
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[O1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 100, i32 0
; CHECK: [[O2:%[a-zA-Z0-9_.]+]] = add i32 [[O1]], 30
; CHECK: [[O3:%[a-zA-Z0-9_.]+]] = select i1 %f2, i32 [[O2]], i32 [[O1]]
; CHECK: [[EXT:%[a-zA-Z0-9_.]+]] = sext i8 %dyn to i32
; CHECK: [[O4:%[a-zA-Z0-9_.]+]] = add i32 [[O3]], [[EXT]]
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 [[O4]], i32 [[O3]]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: add i8
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: add i8
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Shared select chain with multi-index array GEPs collapses to 2 loads (not 2^N).
define spir_kernel void @test_select_multi_index_gep_chain(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2, i1 %f3, i1 %f4, i1 %f5) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1a = getelementptr [64 x i32], ptr addrspace(2) %p0, i32 0, i32 1
  %g1b = getelementptr [64 x i32], ptr addrspace(2) %p0, i32 0, i32 2
  %p1 = select i1 %f1, ptr addrspace(2) %g1a, ptr addrspace(2) %g1b
  %g2a = getelementptr [64 x i32], ptr addrspace(2) %p1, i32 0, i32 1
  %g2b = getelementptr [64 x i32], ptr addrspace(2) %p1, i32 0, i32 2
  %p2 = select i1 %f2, ptr addrspace(2) %g2a, ptr addrspace(2) %g2b
  %g3a = getelementptr [64 x i32], ptr addrspace(2) %p2, i32 0, i32 1
  %g3b = getelementptr [64 x i32], ptr addrspace(2) %p2, i32 0, i32 2
  %p3 = select i1 %f3, ptr addrspace(2) %g3a, ptr addrspace(2) %g3b
  %g4a = getelementptr [64 x i32], ptr addrspace(2) %p3, i32 0, i32 1
  %g4b = getelementptr [64 x i32], ptr addrspace(2) %p3, i32 0, i32 2
  %p4 = select i1 %f4, ptr addrspace(2) %g4a, ptr addrspace(2) %g4b
  %g5a = getelementptr [64 x i32], ptr addrspace(2) %p4, i32 0, i32 1
  %g5b = getelementptr [64 x i32], ptr addrspace(2) %p4, i32 0, i32 2
  %p5 = select i1 %f5, ptr addrspace(2) %g5a, ptr addrspace(2) %g5b
  %v = load i32, ptr addrspace(2) %p5, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_multi_index_gep_chain(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[M1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 1, i32 2
; CHECK: [[M2A:%[a-zA-Z0-9_.]+]] = add i32 [[M1]], 1
; CHECK: [[M2B:%[a-zA-Z0-9_.]+]] = add i32 [[M1]], 2
; CHECK: [[M2:%[a-zA-Z0-9_.]+]] = select i1 %f2, i32 [[M2A]], i32 [[M2B]]
; CHECK: [[M3A:%[a-zA-Z0-9_.]+]] = add i32 [[M2]], 1
; CHECK: [[M3B:%[a-zA-Z0-9_.]+]] = add i32 [[M2]], 2
; CHECK: [[M3:%[a-zA-Z0-9_.]+]] = select i1 %f3, i32 [[M3A]], i32 [[M3B]]
; CHECK: [[M4A:%[a-zA-Z0-9_.]+]] = add i32 [[M3]], 1
; CHECK: [[M4B:%[a-zA-Z0-9_.]+]] = add i32 [[M3]], 2
; CHECK: [[M4:%[a-zA-Z0-9_.]+]] = select i1 %f4, i32 [[M4A]], i32 [[M4B]]
; CHECK: [[M5A:%[a-zA-Z0-9_.]+]] = add i32 [[M4]], 1
; CHECK: [[M5B:%[a-zA-Z0-9_.]+]] = add i32 [[M4]], 2
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f5, i32 [[M5A]], i32 [[M5B]]
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Inner selects with literal undef/constant conditions or identical operands
; fold in collectSelectDag without emitting select/br on undef or null loads.
define spir_kernel void @test_select_inner_trivial(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1 = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %u = select i1 undef, ptr addrspace(2) null, ptr addrspace(2) %g1
  %k = select i1 true, ptr addrspace(2) %u, ptr addrspace(2) @c
  %same = select i1 %c1, ptr addrspace(2) %k, ptr addrspace(2) %k
  %sel = select i1 %c1, ptr addrspace(2) %same, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_inner_trivial(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: select i1 undef
; CHECK-NOT: br i1 undef
; CHECK-NOT: load i32, ptr addrspace(2) null
; CHECK-NOT: load i32, ptr addrspace(2) @c
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %c1, i32 1, i32 0
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: select i1 undef
; CHECK-NOT: br i1 undef
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: select i1 undef
; CHECK-NOT: br i1 undef
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Single-leaf DAG with GEP collapses to one GEP + load without branching.
define spir_kernel void @test_select_single_leaf_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %t = select i1 true, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %p0 = select i1 %c0, ptr addrspace(2) %t, ptr addrspace(2) @b
  %g1 = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %c1, ptr addrspace(2) %g1, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_single_leaf_gep(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: br i1
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %c1, i32 1, i32 0
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: br i1
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Declaration intrinsic stripped by getUnderlyingObject preserves provenance.
define spir_kernel void @test_launder_invariant_group(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %cmp) {
entry:
  %l = call ptr addrspace(2) @llvm.launder.invariant.group.p2(ptr addrspace(2) @b)
  %sel = select i1 %cmp, ptr addrspace(2) %l, ptr addrspace(2) %arg
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_launder_invariant_group(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %l
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Negative constant index and scaled dynamic outer array index (ElemStep != 1).
define spir_kernel void @test_select_negative_and_scaled_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i32 %row) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g = getelementptr [4 x i32], ptr addrspace(2) %p0, i32 %row, i32 -1
  %p1 = select i1 %f1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_negative_and_scaled_gep(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[SCALED:%[a-zA-Z0-9_.]+]] = mul i32 %row, 4
; CHECK: [[SUM:%[a-zA-Z0-9_.]+]] = add i32 -1, [[SCALED]]
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 [[SUM]], i32 0
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Mixed GEP element sizes ([2 x i32] first, i32 second) collapse regardless of
; operand order using the smallest array-stripped element type (i32).
define spir_kernel void @test_select_mixed_elem_sizes(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1a = getelementptr [2 x i32], ptr addrspace(2) %p0, i32 1
  %g1b = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %f1, ptr addrspace(2) %g1a, ptr addrspace(2) %g1b
  %g2a = getelementptr [2 x i32], ptr addrspace(2) %p1, i32 1
  %g2b = getelementptr i32, ptr addrspace(2) %p1, i32 1
  %p2 = select i1 %f2, ptr addrspace(2) %g2a, ptr addrspace(2) %g2b
  %v = load i32, ptr addrspace(2) %p2, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_mixed_elem_sizes(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[S1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 2, i32 1
; CHECK: [[A2A:%[a-zA-Z0-9_.]+]] = add i32 [[S1]], 2
; CHECK: [[A2B:%[a-zA-Z0-9_.]+]] = add i32 [[S1]], 1
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f2, i32 [[A2A]], i32 [[A2B]]
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Struct-member GEP into a Private struct constant keeps constant field indices
; instead of emitting a dynamic index into @s_mixed.
define spir_kernel void @test_select_struct_field(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @s_mixed, ptr addrspace(2) %arg
  %g = getelementptr { i32, float, i32 }, ptr addrspace(2) %p0, i32 0, i32 2
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_struct_field(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i32, ptr addrspace(2) @s_mixed, i32 %
; CHECK-DAG: getelementptr { i32, float, i32 }, ptr addrspace(2) @s_mixed, i32 0, i32 2
; CHECK-DAG: getelementptr { i32, float, i32 }, ptr addrspace(2) %arg, i32 0, i32 2
; CHECK-DAG: load i32, ptr addrspace(2) @s_mixed
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i32, ptr addrspace(2) @s_mixed, i32 %
; CHECK: ret void

; Sub-struct byte GEP on a Private struct constant falls back to per-arm
; lowering rather than emitting a dynamic byte GEP on @s_mixed.
define spir_kernel void @test_select_substruct_byte_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @s_mixed, ptr addrspace(2) %arg
  %g = getelementptr i8, ptr addrspace(2) %p0, i32 8
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_substruct_byte_gep(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i8, ptr addrspace(2) @s_mixed, i32 %
; CHECK-DAG: getelementptr i8, ptr addrspace(2) @s_mixed, i32 8
; CHECK-DAG: getelementptr i8, ptr addrspace(2) %arg, i32 8
; CHECK-DAG: load i32, ptr addrspace(2) @s_mixed
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i8, ptr addrspace(2) @s_mixed, i32 %
; CHECK: ret void

; Duplicate-predecessor PHI with identical ConstantExpr incoming values shares
; one materialized instruction and emits valid deduplicated tag PHI entries.
define spir_kernel void @test_phi_duplicate_pred_const_expr(ptr addrspace(1) %out, ptr addrspace(2) %arg, i32 %x) {
entry:
  switch i32 %x, label %other [
    i32 1, label %m
    i32 2, label %m
  ]
other:
  br label %m
m:
  %p = phi ptr addrspace(2) [ getelementptr (i8, ptr addrspace(2) @b, i32 8), %entry ], [ getelementptr (i8, ptr addrspace(2) @b, i32 8), %entry ], [ %arg, %other ]
  %v = load i32, ptr addrspace(2) %p, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_phi_duplicate_pred_const_expr(
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: %p.cond = phi i1 [ true, %entry ], [ true, %entry ], [ false, %other ]
; CHECK-DAG: load i32, ptr addrspace(2) %{{[0-9]+}}
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: phi ptr addrspace(2)
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Recursive helper swapping parameters into @b is still detected as returning a
; rehomed Private pointer (no false negative on call-context cycle).
define internal spir_func ptr addrspace(2) @rec_swap(ptr addrspace(2) %p, ptr addrspace(2) %q, i1 %c) {
entry:
  br i1 %c, label %ret_p, label %recurse
ret_p:
  ret ptr addrspace(2) %p
recurse:
  %r = call spir_func ptr addrspace(2) @rec_swap(ptr addrspace(2) %q, ptr addrspace(2) @b, i1 %c)
  ret ptr addrspace(2) %r
}

define spir_kernel void @test_recursive_rehomed_provenance(ptr addrspace(1) %out, ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c1, i1 %c2) {
entry:
  %r = call spir_func ptr addrspace(2) @rec_swap(ptr addrspace(2) %a1, ptr addrspace(2) %a2, i1 %c1)
  %sel = select i1 %c2, ptr addrspace(2) %r, ptr addrspace(2) %a1
  %v = load i32, ptr addrspace(2) %sel, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_recursive_rehomed_provenance(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-DAG: load i32, ptr addrspace(2) %r
; CHECK-DAG: load i32, ptr addrspace(2) %a1
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK: ret void

; Whole-struct stride over an array of structs is allowed to flatten into 2 loads.
define spir_kernel void @test_select_array_of_structs(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @s_arr, ptr addrspace(2) %arg
  %g1 = getelementptr { i32, float, i32 }, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %f1, ptr addrspace(2) %g1, ptr addrspace(2) %p0
  %g2 = getelementptr { i32, float, i32 }, ptr addrspace(2) %p1, i32 1
  %p2 = select i1 %f2, ptr addrspace(2) %g2, ptr addrspace(2) %p1
  %fld = getelementptr { i32, float, i32 }, ptr addrspace(2) %p2, i32 0, i32 2
  %v = load i32, ptr addrspace(2) %fld, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_array_of_structs(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[A1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 1, i32 0
; CHECK: [[A2:%[a-zA-Z0-9_.]+]] = add i32 [[A1]], 1
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f2, i32 [[A2]], i32 [[A1]]
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[S_OFF:%[a-zA-Z0-9_.]+]] = getelementptr { i32, float, i32 }, ptr addrspace(2) @s_arr, i32 [[OFF]]
; CHECK-NEXT: [[S_FLD:%[a-zA-Z0-9_.]+]] = getelementptr { i32, float, i32 }, ptr addrspace(2) [[S_OFF]], i32 0, i32 2
; CHECK-NEXT: load i32, ptr addrspace(2) [[S_FLD]], align 4
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr { i32, float, i32 }, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: [[ARG_FLD:%[a-zA-Z0-9_.]+]] = getelementptr { i32, float, i32 }, ptr addrspace(2) [[ARG_OFF]], i32 0, i32 2
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_FLD]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Struct-field leaf into [4 x { i32, float, i32 }] with ElemTy = { i32, float, i32 }
; must reject dynamic single-index GEP on the Private leaf.
define spir_kernel void @test_select_struct_field_leaf_reject(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %fld = getelementptr [4 x { i32, float, i32 }], ptr addrspace(2) @s_arr, i32 0, i32 0, i32 2
  %p0 = select i1 %c0, ptr addrspace(2) %fld, ptr addrspace(2) %arg
  %g = getelementptr { i32, float, i32 }, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_struct_field_leaf_reject(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr { i32, float, i32 }, ptr addrspace(2) %fld, i32 %
; CHECK-DAG: getelementptr { i32, float, i32 }, ptr addrspace(2) %fld, i32 1
; CHECK-DAG: load i32, ptr addrspace(2) %fld
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr { i32, float, i32 }, ptr addrspace(2) %fld, i32 %
; CHECK: ret void

; Array-member leaf inside [4 x { i32, [2 x i32] }] with outer struct ElemTy
; must reject dynamic single-index GEP (wrong array dimension).
define spir_kernel void @test_select_nested_arr_struct_stride_reject(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %base = getelementptr [4 x { i32, [2 x i32] }], ptr addrspace(2) @s_arr_nested, i32 0, i32 0, i32 1, i32 0
  %p0 = select i1 %c0, ptr addrspace(2) %base, ptr addrspace(2) %arg
  %g = getelementptr { i32, [2 x i32] }, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_nested_arr_struct_stride_reject(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr { i32, [2 x i32] }, ptr addrspace(2) %base, i32 %
; CHECK-DAG: getelementptr { i32, [2 x i32] }, ptr addrspace(2) %base, i32 1
; CHECK-DAG: load i32, ptr addrspace(2) %base
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr { i32, [2 x i32] }, ptr addrspace(2) %base, i32 %
; CHECK: ret void

; Same-sized non-struct ElemTy (i64) on [4 x { i32, float }] must reject
; dynamic GEP folding to avoid ReplacePointerBitcast crashes.
define spir_kernel void @test_select_struct_arr_i64_reject(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @s_pair_arr, ptr addrspace(2) %arg
  %g = getelementptr i64, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_struct_arr_i64_reject(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i64, ptr addrspace(2) @s_pair_arr, i32 %
; CHECK-DAG: getelementptr i64, ptr addrspace(2) @s_pair_arr, i32 1
; CHECK-DAG: load i32, ptr addrspace(2) @s_pair_arr
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i64, ptr addrspace(2) @s_pair_arr, i32 %
; CHECK: ret void

; Non-array Private globals (single struct and scalar) must reject dynamic
; single-index GEPs even when ElemTy matches the global's value type.
define spir_kernel void @test_select_non_array_struct_reject(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @s_mixed, ptr addrspace(2) %arg
  %g = getelementptr { i32, float, i32 }, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_non_array_struct_reject(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr { i32, float, i32 }, ptr addrspace(2) @s_mixed, i32 %
; CHECK-DAG: getelementptr { i32, float, i32 }, ptr addrspace(2) @s_mixed, i32 1
; CHECK-DAG: load i32, ptr addrspace(2) @s_mixed
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr { i32, float, i32 }, ptr addrspace(2) @s_mixed, i32 %
; CHECK: ret void

define spir_kernel void @test_select_scalar_global_reject(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %c1) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @k_scalar, ptr addrspace(2) %arg
  %g = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %c1, ptr addrspace(2) %g, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_scalar_global_reject(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i32, ptr addrspace(2) @k_scalar, i32 %
; CHECK-DAG: getelementptr i32, ptr addrspace(2) @k_scalar, i32 1
; CHECK-DAG: load i32, ptr addrspace(2) @k_scalar
; CHECK-DAG: load i32, ptr addrspace(2) %arg
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: getelementptr i32, ptr addrspace(2) @k_scalar, i32 %
; CHECK: ret void

; Array member of a struct global allows dynamic offsetting by its direct
; element type, keeping a 5-step GEP/select chain bounded to 2 loads (not 2^5).
define spir_kernel void @test_select_struct_array_member_chain(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2, i1 %f3, i1 %f4, i1 %f5) {
entry:
  %base = getelementptr { float, [64 x i32] }, ptr addrspace(2) @s_arr_member, i32 0, i32 1, i32 0
  %p0 = select i1 %c0, ptr addrspace(2) %base, ptr addrspace(2) %arg
  %g1a = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %g1b = getelementptr i32, ptr addrspace(2) %p0, i32 2
  %p1 = select i1 %f1, ptr addrspace(2) %g1a, ptr addrspace(2) %g1b
  %g2a = getelementptr i32, ptr addrspace(2) %p1, i32 1
  %g2b = getelementptr i32, ptr addrspace(2) %p1, i32 2
  %p2 = select i1 %f2, ptr addrspace(2) %g2a, ptr addrspace(2) %g2b
  %g3a = getelementptr i32, ptr addrspace(2) %p2, i32 1
  %g3b = getelementptr i32, ptr addrspace(2) %p2, i32 2
  %p3 = select i1 %f3, ptr addrspace(2) %g3a, ptr addrspace(2) %g3b
  %g4a = getelementptr i32, ptr addrspace(2) %p3, i32 1
  %g4b = getelementptr i32, ptr addrspace(2) %p3, i32 2
  %p4 = select i1 %f4, ptr addrspace(2) %g4a, ptr addrspace(2) %g4b
  %g5a = getelementptr i32, ptr addrspace(2) %p4, i32 1
  %g5b = getelementptr i32, ptr addrspace(2) %p4, i32 2
  %p5 = select i1 %f5, ptr addrspace(2) %g5a, ptr addrspace(2) %g5b
  %v = load i32, ptr addrspace(2) %p5, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_struct_array_member_chain(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[BASE_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %base, i32 [[OFF:%[a-zA-Z0-9_.]+]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[BASE_OFF]], align 4
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Mixed non-array GEP element types (i64 on true arm first, i32 on false arm)
; pick common ElemTy = i32 via GCD regardless of visit order (2 loads, not 2^N).
define spir_kernel void @test_select_mixed_i64_i32_order(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i1 %f2, i1 %f3) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %g1a = getelementptr i64, ptr addrspace(2) %p0, i32 1
  %g1b = getelementptr i32, ptr addrspace(2) %p0, i32 1
  %p1 = select i1 %f1, ptr addrspace(2) %g1a, ptr addrspace(2) %g1b
  %g2a = getelementptr i64, ptr addrspace(2) %p1, i32 1
  %g2b = getelementptr i32, ptr addrspace(2) %p1, i32 1
  %p2 = select i1 %f2, ptr addrspace(2) %g2a, ptr addrspace(2) %g2b
  %g3a = getelementptr i64, ptr addrspace(2) %p2, i32 1
  %g3b = getelementptr i32, ptr addrspace(2) %p2, i32 1
  %p3 = select i1 %f3, ptr addrspace(2) %g3a, ptr addrspace(2) %g3b
  %v = load i32, ptr addrspace(2) %p3, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_mixed_i64_i32_order(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[S1:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 2, i32 1
; CHECK: [[A2A:%[a-zA-Z0-9_.]+]] = add i32 [[S1]], 2
; CHECK: [[A2B:%[a-zA-Z0-9_.]+]] = add i32 [[S1]], 1
; CHECK: [[S2:%[a-zA-Z0-9_.]+]] = select i1 %f2, i32 [[A2A]], i32 [[A2B]]
; CHECK: [[A3A:%[a-zA-Z0-9_.]+]] = add i32 [[S2]], 2
; CHECK: [[A3B:%[a-zA-Z0-9_.]+]] = add i32 [[S2]], 1
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f3, i32 [[A3A]], i32 [[A3B]]
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i32, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void

; Outer coarse GEP (i32) wrapping an inner dynamic fine GEP (i8) picks common
; ElemTy = i8 via pre-scan and collapses into 2 loads.
define spir_kernel void @test_select_coarse_over_fine_gep(ptr addrspace(1) %out, ptr addrspace(2) %arg, i1 %c0, i1 %f1, i32 %dyn) {
entry:
  %p0 = select i1 %c0, ptr addrspace(2) @b, ptr addrspace(2) %arg
  %inner = getelementptr i8, ptr addrspace(2) %p0, i32 %dyn
  %outer = getelementptr i32, ptr addrspace(2) %inner, i32 1
  %p1 = select i1 %f1, ptr addrspace(2) %outer, ptr addrspace(2) %p0
  %v = load i32, ptr addrspace(2) %p1, align 4
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}
; CHECK-LABEL: define spir_kernel void @test_select_coarse_over_fine_gep(
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ADD:%[a-zA-Z0-9_.]+]] = add i32 %dyn, 4
; CHECK: [[OFF:%[a-zA-Z0-9_.]+]] = select i1 %f1, i32 [[ADD]], i32 0
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[B_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i8, ptr addrspace(2) @b, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[B_OFF]], align 4
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: [[ARG_OFF:%[a-zA-Z0-9_.]+]] = getelementptr i8, ptr addrspace(2) %arg, i32 [[OFF]]
; CHECK-NEXT: load i32, ptr addrspace(2) [[ARG_OFF]], align 4
; CHECK-NOT: select i1 {{.*}} ptr addrspace(2)
; CHECK-NOT: load i32, ptr addrspace(2)
; CHECK: ret void
