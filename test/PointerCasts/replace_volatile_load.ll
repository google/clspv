; RUN: clspv-opt %s -o %t.ll --passes=replace-pointer-bitcast
; RUN: FileCheck %s < %t.ll

; ReplacePointerBitcastPass must preserve volatility on replacement loads,
; delete replaced volatile loads so memory is not read twice, and leave
; unreplaced volatile loads (such as an unused GEP index from ReduceType)
; untouched in CleanModule.

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@a16 = internal addrspace(3) global [16 x i32] undef, align 4
@a4 = internal addrspace(3) global [4 x i32] undef, align 4

; CHECK-LABEL: define spir_kernel void @alloca_volatile_load(
; CHECK: [[BUF:%[^ ]+]] = alloca [4 x i32], align 4
; CHECK-NEXT: [[GEP:%[^ ]+]] = getelementptr [4 x i32], ptr [[BUF]], i32 0, i32 1
; CHECK-NEXT: store i32 42, ptr [[GEP]], align 4
; CHECK-NEXT: [[GEP0:%[^ ]+]] = getelementptr i32, ptr [[GEP]], i32 0
; CHECK-NEXT: [[LD:%[^ ]+]] = load volatile i32, ptr [[GEP0]], align 4
; CHECK-NEXT: [[VEC:%[^ ]+]] = bitcast i32 [[LD]] to <4 x i8>
; CHECK-NEXT: [[VAL:%[^ ]+]] = extractelement <4 x i8> [[VEC]], i32 0
; CHECK-NEXT: [[EXT:%[^ ]+]] = zext i8 [[VAL]] to i32
; CHECK-NEXT: store i32 [[EXT]], ptr addrspace(1) %out, align 4
; CHECK-NEXT: ret void
define spir_kernel void @alloca_volatile_load(ptr addrspace(1) %out) {
entry:
  %buf = alloca [4 x i32], align 4
  %p = getelementptr [4 x i32], ptr %buf, i32 0, i32 1
  store i32 42, ptr %p, align 4
  %v = load volatile i8, ptr %p, align 1
  %ext = zext i8 %v to i32
  store i32 %ext, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @local_volatile_load(
; CHECK: [[GEP:%[^ ]+]] = getelementptr [16 x i32], ptr addrspace(3) @a16, i32 0, i32 1
; CHECK-NEXT: [[GEP0:%[^ ]+]] = getelementptr i32, ptr addrspace(3) [[GEP]], i32 0
; CHECK-NEXT: [[LD:%[^ ]+]] = load volatile i32, ptr addrspace(3) [[GEP0]], align 4
; CHECK-NEXT: [[VEC:%[^ ]+]] = bitcast i32 [[LD]] to <4 x i8>
; CHECK-NEXT: [[VAL:%[^ ]+]] = extractelement <4 x i8> [[VEC]], i32 0
; CHECK-NEXT: [[EXT:%[^ ]+]] = sext i8 [[VAL]] to i32
; CHECK-NEXT: store i32 [[EXT]], ptr addrspace(1) %out, align 4
; CHECK-NEXT: ret void
define spir_kernel void @local_volatile_load(ptr addrspace(1) %out) {
entry:
  %p = getelementptr [16 x i32], ptr addrspace(3) @a16, i32 0, i32 1
  %v = load volatile i8, ptr addrspace(3) %p, align 4
  %ext = sext i8 %v to i32
  store i32 %ext, ptr addrspace(1) %out, align 4
  ret void
}

; CHECK-LABEL: define spir_kernel void @volatile_index_load(
; CHECK: [[IDX:%[^ ]+]] = load volatile i32, ptr addrspace(1) %idx_ptr, align 4
; CHECK-NEXT: [[E0:%[^ ]+]] = extractelement <4 x i32> %val, i64 0
; CHECK-NEXT: [[E1:%[^ ]+]] = extractelement <4 x i32> %val, i64 1
; CHECK-NEXT: [[E2:%[^ ]+]] = extractelement <4 x i32> %val, i64 2
; CHECK-NEXT: [[E3:%[^ ]+]] = extractelement <4 x i32> %val, i64 3
; CHECK-NEXT: [[A0:%[^ ]+]] = insertvalue [4 x i32] poison, i32 [[E0]], 0
; CHECK-NEXT: [[A1:%[^ ]+]] = insertvalue [4 x i32] [[A0]], i32 [[E1]], 1
; CHECK-NEXT: [[A2:%[^ ]+]] = insertvalue [4 x i32] [[A1]], i32 [[E2]], 2
; CHECK-NEXT: [[A3:%[^ ]+]] = insertvalue [4 x i32] [[A2]], i32 [[E3]], 3
; CHECK-NEXT: store [4 x i32] [[A3]], ptr addrspace(3) @a4, align 4
; CHECK-NEXT: ret void
define spir_kernel void @volatile_index_load(ptr addrspace(1) %idx_ptr, <4 x i32> %val) {
entry:
  %idx = load volatile i32, ptr addrspace(1) %idx_ptr, align 4
  %p = getelementptr i32, ptr addrspace(3) @a4, i32 %idx
  store <4 x i32> %val, ptr addrspace(3) %p, align 16
  ret void
}
