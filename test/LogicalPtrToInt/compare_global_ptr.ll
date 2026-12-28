; RUN: clspv-opt %s -o %t.ll --passes=logical-pointer-to-int
; RUN: FileCheck %s --implicit-check-not="ptrtoint (" < %t.ll

; RUN: clspv -x=ir --physical-storage-buffers --arch=spir64 --spv-version=1.5 %s -o %t.spv
; RUN: spirv-dis %t.spv -o %t.spvasm
; RUN: FileCheck --check-prefix=SPV --implicit-check-not=OpConvertPtrToU %s < %t.spvasm
; RUN: spirv-val --target-env vulkan1.3 %t.spv

; Regression tests for LogicalPointerToIntPass comparing a logical pointer
; against a GlobalVariable (or other constant pointer) directly. Creating the
; PtrToInt without IRBuilder constant folding prevents GlobalVariables from
; collapsing into ConstantExprs that skip conversion.

target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024-n8:16:32:64-G1"
target triple = "spirv64-unknown-vulkan"

; LogicalPointerToIntPass assigns 64-bit base addresses starting at
; 0x1000000000000000 (1152921504606846976) for @a and spaced by MaxAllocSize
; 0x0000100000000000, giving 0x1000100000000000 (1152939096792891392) for @b.

@a = internal addrspace(3) global [64 x i32] undef, align 4
@b = internal addrspace(3) global [64 x i32] undef, align 4

declare spir_func i64 @_Z12get_local_idj(i32)

; SPV-DAG: OpEntryPoint GLCompute [[CMP_RHS:%[^ ]+]] "cmp_gep_rhs_gv"
; SPV-DAG: OpEntryPoint GLCompute [[CMP_LHS:%[^ ]+]] "cmp_lhs_gv_gep"
; SPV-DAG: OpEntryPoint GLCompute [[CMP_TWO:%[^ ]+]] "cmp_two_gvs"
; SPV-DAG: OpEntryPoint GLCompute [[CMP_NULL:%[^ ]+]] "cmp_gv_null"
; SPV-DAG: [[UINT:%[^ ]+]] = OpTypeInt 32 0
; SPV-DAG: [[BOOL:%[^ ]+]] = OpTypeBool
; SPV-DAG: [[UINT_0:%[^ ]+]] = OpConstant [[UINT]] 0{{$}}
; SPV-DAG: [[UINT_1:%[^ ]+]] = OpConstant [[UINT]] 1{{$}}

; CHECK-LABEL: define spir_kernel void @cmp_gep_rhs_gv(
; CHECK: [[SHL:%[^ ]+]] = shl i64 %i, 2
; CHECK: [[ADDR:%[^ ]+]] = add i64 [[BASE:1152921504606846976]], [[SHL]]
; CHECK: [[CMP:%[^ ]+]] = icmp eq i64 [[ADDR]], [[BASE]]
; CHECK: %v = zext i1 [[CMP]] to i32
; SPV: [[CMP_RHS]] = OpFunction
; SPV: [[EQ:%[^ ]+]] = OpIEqual [[BOOL]]
; SPV: [[RES_RHS:%[^ ]+]] = OpSelect [[UINT]] [[EQ]] [[UINT_1]] [[UINT_0]]
; SPV: OpStore {{%[^ ]+}} [[RES_RHS]] Aligned 4
; SPV: OpFunctionEnd
define spir_kernel void @cmp_gep_rhs_gv(ptr addrspace(1) %out) {
  %i = call spir_func i64 @_Z12get_local_idj(i32 0)
  %p = getelementptr i32, ptr addrspace(3) @a, i64 %i
  %c = icmp eq ptr addrspace(3) %p, @a
  %v = zext i1 %c to i32
  %o = getelementptr i32, ptr addrspace(1) %out, i64 %i
  store i32 %v, ptr addrspace(1) %o, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @cmp_lhs_gv_gep(
; CHECK: [[SHL:%[^ ]+]] = shl i64 %i, 2
; CHECK: [[ADDR:%[^ ]+]] = add i64 [[BASE:1152921504606846976]], [[SHL]]
; CHECK: [[CMP:%[^ ]+]] = icmp ne i64 [[BASE]], [[ADDR]]
; CHECK: %v = zext i1 [[CMP]] to i32
; SPV: [[CMP_LHS]] = OpFunction
; SPV: [[NE:%[^ ]+]] = OpINotEqual [[BOOL]]
; SPV: [[RES_LHS:%[^ ]+]] = OpSelect [[UINT]] [[NE]] [[UINT_1]] [[UINT_0]]
; SPV: OpStore {{%[^ ]+}} [[RES_LHS]] Aligned 4
; SPV: OpFunctionEnd
define spir_kernel void @cmp_lhs_gv_gep(ptr addrspace(1) %out) {
  %i = call spir_func i64 @_Z12get_local_idj(i32 0)
  %p = getelementptr i32, ptr addrspace(3) @a, i64 %i
  %c = icmp ne ptr addrspace(3) @a, %p
  %v = zext i1 %c to i32
  %o = getelementptr i32, ptr addrspace(1) %out, i64 %i
  store i32 %v, ptr addrspace(1) %o, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @cmp_two_gvs(
; CHECK: [[CMP:%[^ ]+]] = icmp eq i64 1152921504606846976, 1152939096792891392
; CHECK: %v = zext i1 [[CMP]] to i32
; SPV: [[CMP_TWO]] = OpFunction
; SPV: OpStore {{%[^ ]+}} [[UINT_0]] Aligned 4
; SPV: OpFunctionEnd
define spir_kernel void @cmp_two_gvs(ptr addrspace(1) %out) {
  %c = icmp eq ptr addrspace(3) @a, @b
  %v = zext i1 %c to i32
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @cmp_gv_null(
; CHECK: [[CMP:%[^ ]+]] = icmp eq i64 1152921504606846976, 0
; CHECK: %v = zext i1 [[CMP]] to i32
; SPV: [[CMP_NULL]] = OpFunction
; SPV: OpStore {{%[^ ]+}} [[UINT_0]] Aligned 4
; SPV: OpFunctionEnd
define spir_kernel void @cmp_gv_null(ptr addrspace(1) %out) {
  %c = icmp eq ptr addrspace(3) @a, null
  %v = zext i1 %c to i32
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @cmp_gep_poison(
; CHECK: [[CMP:%[^ ]+]] = icmp eq i64 {{%[^ ]+}}, poison
; CHECK: %v = zext i1 [[CMP]] to i32
define spir_kernel void @cmp_gep_poison(ptr addrspace(1) %out) {
  %i = call spir_func i64 @_Z12get_local_idj(i32 0)
  %p = getelementptr i32, ptr addrspace(3) @a, i64 %i
  %c = icmp eq ptr addrspace(3) %p, poison
  %v = zext i1 %c to i32
  store i32 %v, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @ptrtoint_poison(
; CHECK: store i64 poison, ptr addrspace(1) %out, align 8
define spir_kernel void @ptrtoint_poison(ptr addrspace(1) %out) {
  %v = ptrtoint ptr addrspace(3) poison to i64
  store i64 %v, ptr addrspace(1) %out, align 8
  ret void
}
