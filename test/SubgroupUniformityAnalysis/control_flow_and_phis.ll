; RUN: clspv-opt %s --passes="print<clspv-subgroup-uniformity>" -o %t.ll 2> %t.out.txt
; RUN: FileCheck %s < %t.out.txt

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

declare spir_func i32 @_Z22get_sub_group_local_idv()

; Uniform diamond: both arms and merge have uniform CF. A PHI with uniform
; incoming values is uniform; a PHI with a divergent incoming value has uniform
; CF but a divergent value.
; CHECK-LABEL: SubgroupUniformityInfo for function 'uniform_diamond':
; CHECK: BB %entry [UNIFORM_CF]:
; CHECK: [TERM_UNIFORM]  br i1 %cond, label %then, label %else
; CHECK: BB %then [UNIFORM_CF]:
; CHECK: [TERM_UNIFORM]  br label %merge
; CHECK: BB %else [UNIFORM_CF]:
; CHECK: [TERM_UNIFORM]  br label %merge
; CHECK: BB %merge [UNIFORM_CF]:
; CHECK: [UNIFORM] [PHI_CF_UNIFORM]  %phi_u = phi i32 [ 1, %then ], [ 2, %else ]
; CHECK: [DIVERGENT] [PHI_CF_UNIFORM]  %phi_d = phi i32 [ %lane, %then ], [ 0, %else ]
define spir_kernel void @uniform_diamond(i32 %n) {
entry:
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  %cond = icmp sgt i32 %n, 0
  br i1 %cond, label %then, label %else

then:
  br label %merge

else:
  br label %merge

merge:
  %phi_u = phi i32 [ 1, %then ], [ 2, %else ]
  %phi_d = phi i32 [ %lane, %then ], [ 0, %else ]
  ret void
}

; Divergent diamond branching directly from %entry: conservatively treats
; %merge as DIVERGENT_CF because %entry (FromBB) has a divergent terminator,
; and the merge PHI is divergent with PHI_CF_DIVERGENT despite constant inputs.
; CHECK-LABEL: SubgroupUniformityInfo for function 'divergent_diamond':
; CHECK: BB %entry [UNIFORM_CF]:
; CHECK: [TERM_DIVERGENT]  br i1 %cond, label %then, label %else
; CHECK: BB %then [DIVERGENT_CF]:
; CHECK: BB %else [DIVERGENT_CF]:
; CHECK: BB %merge [DIVERGENT_CF]:
; CHECK: [DIVERGENT] [PHI_CF_DIVERGENT]  %phi_c = phi i32 [ 1, %then ], [ 2, %else ]
define spir_kernel void @divergent_diamond() {
entry:
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  %cond = icmp ult i32 %lane, 8
  br i1 %cond, label %then, label %else

then:
  br label %merge

else:
  br label %merge

merge:
  %phi_c = phi i32 [ 1, %then ], [ 2, %else ]
  ret void
}

; Divergent interior diamond: %hdr is strictly between %entry and %merge and is
; post-dominated by %merge, so %merge reconverges to UNIFORM_CF relative to
; %entry while %then/%else remain DIVERGENT_CF and %phi_c stays PHI_CF_DIVERGENT.
; CHECK-LABEL: SubgroupUniformityInfo for function 'divergent_interior_diamond':
; CHECK: BB %entry [UNIFORM_CF]:
; CHECK: BB %hdr [UNIFORM_CF]:
; CHECK: [TERM_DIVERGENT]  br i1 %cond, label %then, label %else
; CHECK: BB %then [DIVERGENT_CF]:
; CHECK: BB %else [DIVERGENT_CF]:
; CHECK: BB %merge [UNIFORM_CF]:
; CHECK: [DIVERGENT] [PHI_CF_DIVERGENT]  %phi_c = phi i32 [ 1, %then ], [ 2, %else ]
define spir_kernel void @divergent_interior_diamond() {
entry:
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  br label %hdr

hdr:
  %cond = icmp ult i32 %lane, 8
  br i1 %cond, label %then, label %else

then:
  br label %merge

else:
  br label %merge

merge:
  %phi_c = phi i32 [ 1, %then ], [ 2, %else ]
  ret void
}

; Uniform counted loop: exercises cyclic PHI memoization (kInProgress).
; CHECK-LABEL: SubgroupUniformityInfo for function 'uniform_loop':
; CHECK: BB %loop [UNIFORM_CF]:
; CHECK: [UNIFORM] [PHI_CF_UNIFORM]  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
; CHECK: [UNIFORM]  %next = add i32 %i, 1
; CHECK: [TERM_UNIFORM]  br i1 %cmp, label %loop, label %exit
; CHECK: BB %exit [UNIFORM_CF]:
define spir_kernel void @uniform_loop(i32 %n) {
entry:
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  %cmp = icmp slt i32 %next, %n
  br i1 %cmp, label %loop, label %exit

exit:
  ret void
}

; Divergent loop trip count: latch branch depends on lane ID, so the loop PHI
; is divergent with divergent PHI CF.
; CHECK-LABEL: SubgroupUniformityInfo for function 'divergent_loop':
; CHECK: BB %loop [DIVERGENT_CF]:
; CHECK: [DIVERGENT] [PHI_CF_DIVERGENT]  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
; CHECK: [TERM_DIVERGENT]  br i1 %cmp, label %loop, label %exit
; CHECK: BB %exit [UNIFORM_CF]:
define spir_kernel void @divergent_loop() {
entry:
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %next = add i32 %i, 1
  %cmp = icmp ult i32 %next, %lane
  br i1 %cmp, label %loop, label %exit

exit:
  ret void
}

; Switch terminators: uniform switch condition yields UNIFORM_CF and
; PHI_CF_UNIFORM, whereas a lane-dependent switch condition yields DIVERGENT_CF.
; CHECK-LABEL: SubgroupUniformityInfo for function 'uniform_switch':
; CHECK: BB %entry [UNIFORM_CF]:
; CHECK: [TERM_UNIFORM]  switch i32 %mode
; CHECK: BB %c0 [UNIFORM_CF]:
; CHECK: BB %c1 [UNIFORM_CF]:
; CHECK: BB %merge [UNIFORM_CF]:
; CHECK: [UNIFORM] [PHI_CF_UNIFORM]  %p = phi i32 [ 10, %c0 ], [ 20, %c1 ]
define spir_kernel void @uniform_switch(i32 %mode) {
entry:
  switch i32 %mode, label %c1 [
    i32 0, label %c0
  ]

c0:
  br label %merge

c1:
  br label %merge

merge:
  %p = phi i32 [ 10, %c0 ], [ 20, %c1 ]
  ret void
}

; CHECK-LABEL: SubgroupUniformityInfo for function 'divergent_switch':
; CHECK: BB %entry [UNIFORM_CF]:
; CHECK: [TERM_DIVERGENT]  switch i32 %lane
; CHECK: BB %c0 [DIVERGENT_CF]:
; CHECK: BB %c1 [DIVERGENT_CF]:
; CHECK: BB %merge [DIVERGENT_CF]:
; CHECK: [DIVERGENT] [PHI_CF_DIVERGENT]  %p = phi i32 [ 10, %c0 ], [ 20, %c1 ]
define spir_kernel void @divergent_switch() {
entry:
  %lane = call spir_func i32 @_Z22get_sub_group_local_idv()
  switch i32 %lane, label %c1 [
    i32 0, label %c0
  ]

c0:
  br label %merge

c1:
  br label %merge

merge:
  %p = phi i32 [ 10, %c0 ], [ 20, %c1 ]
  ret void
}
