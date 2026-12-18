; RUN: clspv-opt %s -spv-version=1.3 --passes=undo-instcombine -o %t.spv13.ll
; RUN: FileCheck %s --check-prefixes=CHECK,SPV13 < %t.spv13.ll
; RUN: clspv-opt %s -spv-version=1.5 --passes=undo-instcombine -o %t.spv15.ll
; RUN: FileCheck %s --check-prefixes=CHECK,SPV15 < %t.spv15.ll

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

; Cooperative matrix SelectInst is expanded to a branch + PHI in all SPIR-V
; versions because OpSelect does not accept OpTypeCooperativeMatrixKHR.
; CHECK-LABEL: define spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @test_coopmat_select(
; CHECK-NOT: select i1
; CHECK: br i1 %cond, label %sel.true, label %sel.false
; CHECK: sel.true:
; CHECK: br label %entry.sel.merge
; CHECK: sel.false:
; CHECK: br label %entry.sel.merge
; CHECK: entry.sel.merge:
; CHECK: [[PHI:%[a-zA-Z0-9_.]+]] = phi target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) [ %a, %sel.true ], [ %b, %sel.false ]
; CHECK: ret target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) [[PHI]]
define spir_func target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) @test_coopmat_select(
    i1 %cond,
    target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) %a,
    target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) %b) {
entry:
  %sel = select i1 %cond, target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) %a, target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) %b
  ret target("spirv.CooperativeMatrixKHR", float, 3, 8, 16, 2) %sel
}

; Aggregate SelectInst is expanded for SPIR-V < 1.4 and preserved for
; SPIR-V >= 1.4.
; CHECK-LABEL: define spir_func [2 x float] @test_aggregate_select(
; SPV13-NOT: select i1
; SPV13: br i1 %cond, label %sel.true, label %sel.false
; SPV13: [[AGG_PHI:%[a-zA-Z0-9_.]+]] = phi [2 x float] [ %a, %sel.true ], [ %b, %sel.false ]
; SPV13: ret [2 x float] [[AGG_PHI]]
; SPV15: %sel = select i1 %cond, [2 x float] %a, [2 x float] %b
; SPV15-NOT: phi [2 x float]
; SPV15: ret [2 x float] %sel
define spir_func [2 x float] @test_aggregate_select(i1 %cond, [2 x float] %a, [2 x float] %b) {
entry:
  %sel = select i1 %cond, [2 x float] %a, [2 x float] %b
  ret [2 x float] %sel
}
