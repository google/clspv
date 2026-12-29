; RUN: clspv-opt %s --passes="print<clspv-subgroup-uniformity>" -o %t.ll 2> %t.portable.txt
; RUN: FileCheck %s --check-prefix=PORTABLE < %t.portable.txt
; RUN: clspv-opt %s --passes="print<clspv-subgroup-uniformity>" -coopmat-layout=packed32-row-ac-col-b -o %t.ll 2> %t.packed.txt
; RUN: FileCheck %s --check-prefix=PACKED < %t.packed.txt
; RUN: clspv-opt %s --passes="print<clspv-subgroup-uniformity>" -coopmat-layout=packed32-row-ac-col-b -cl-arm-non-uniform-work-group-size -o %t.ll 2> %t.nonuniform.txt
; RUN: FileCheck %s --check-prefix=NONUNIFORM < %t.nonuniform.txt

target datalayout = "e-p:32:32-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"
target triple = "spirv32-unknown-vulkan"

@__spirv_LocalInvocationId = external addrspace(5) global <3 x i32>
@__spirv_GlobalInvocationId = external addrspace(5) global <3 x i32>

declare spir_func i32 @_Z12get_local_idj(i32)
declare spir_func i32 @_Z13get_global_idj(i32)

; Size-1 dimensions (Y and Z) are uniform in both layouts, unless non-uniform
; workgroups are enabled.
; PORTABLE-LABEL: SubgroupUniformityInfo for function 'size_one_yz':
; PORTABLE: Uniform invocation-ID dims: x=0 y=1 z=1
; PORTABLE: [DIVERGENT]  %lid_x = call spir_func i32 @_Z12get_local_idj(i32 0)
; PORTABLE: [UNIFORM]  %lid_y = call spir_func i32 @_Z12get_local_idj(i32 1)
; PORTABLE: [UNIFORM]  %gid_z = call spir_func i32 @_Z13get_global_idj(i32 2)
; PORTABLE: [DIVERGENT]  %spv_x = load i32, ptr addrspace(5) @__spirv_LocalInvocationId
; PORTABLE: [UNIFORM]  %spv_y = load i32, ptr addrspace(5) %gep_y
; PORTABLE: [UNIFORM]  %ext_z = extractelement <3 x i32> %vec_gid, i32 2
;
; PACKED-LABEL: SubgroupUniformityInfo for function 'size_one_yz':
; PACKED: Uniform invocation-ID dims: x=0 y=1 z=1
; PACKED: [DIVERGENT]  %lid_x = call spir_func i32 @_Z12get_local_idj(i32 0)
; PACKED: [UNIFORM]  %lid_y = call spir_func i32 @_Z12get_local_idj(i32 1)
; PACKED: [UNIFORM]  %gid_z = call spir_func i32 @_Z13get_global_idj(i32 2)
;
; NONUNIFORM-LABEL: SubgroupUniformityInfo for function 'size_one_yz':
; NONUNIFORM: Uniform invocation-ID dims: x=0 y=0 z=0
; NONUNIFORM: [DIVERGENT]  %lid_x = call spir_func i32 @_Z12get_local_idj(i32 0)
; NONUNIFORM: [DIVERGENT]  %lid_y = call spir_func i32 @_Z12get_local_idj(i32 1)
; NONUNIFORM: [DIVERGENT]  %gid_z = call spir_func i32 @_Z13get_global_idj(i32 2)
define spir_kernel void @size_one_yz() !reqd_work_group_size !0 {
entry:
  %lid_x = call spir_func i32 @_Z12get_local_idj(i32 0)
  %lid_y = call spir_func i32 @_Z12get_local_idj(i32 1)
  %gid_z = call spir_func i32 @_Z13get_global_idj(i32 2)
  %spv_x = load i32, ptr addrspace(5) @__spirv_LocalInvocationId, align 4
  %gep_y = getelementptr <3 x i32>, ptr addrspace(5) @__spirv_LocalInvocationId, i32 0, i32 1
  %spv_y = load i32, ptr addrspace(5) %gep_y, align 4
  %vec_gid = load <3 x i32>, ptr addrspace(5) @__spirv_GlobalInvocationId, align 16
  %ext_z = extractelement <3 x i32> %vec_gid, i32 2
  ret void
}

; With reqd_work_group_size(16, 4, 2) and no images/samplers, packed32 layout
; treats Y and Z as uniform, whereas portable layout keeps them divergent.
; PORTABLE-LABEL: SubgroupUniformityInfo for function 'wg_16x4x2':
; PORTABLE: Uniform invocation-ID dims: x=0 y=0 z=0
; PORTABLE: [DIVERGENT]  %gid_y = call spir_func i32 @_Z13get_global_idj(i32 1)
; PORTABLE: [DIVERGENT]  %lid_z = call spir_func i32 @_Z12get_local_idj(i32 2)
;
; PACKED-LABEL: SubgroupUniformityInfo for function 'wg_16x4x2':
; PACKED: Uniform invocation-ID dims: x=0 y=1 z=1
; PACKED: [UNIFORM]  %gid_y = call spir_func i32 @_Z13get_global_idj(i32 1)
; PACKED: [UNIFORM]  %lid_z = call spir_func i32 @_Z12get_local_idj(i32 2)
;
; NONUNIFORM-LABEL: SubgroupUniformityInfo for function 'wg_16x4x2':
; NONUNIFORM: Uniform invocation-ID dims: x=0 y=0 z=0
define spir_kernel void @wg_16x4x2() !reqd_work_group_size !1 {
entry:
  %gid_y = call spir_func i32 @_Z13get_global_idj(i32 1)
  %lid_z = call spir_func i32 @_Z12get_local_idj(i32 2)
  ret void
}

; When X is not a multiple of 16, packed32 does not assume Y/Z uniformity.
; PORTABLE-LABEL: SubgroupUniformityInfo for function 'wg_8x4x2':
; PORTABLE: Uniform invocation-ID dims: x=0 y=0 z=0
; PACKED-LABEL: SubgroupUniformityInfo for function 'wg_8x4x2':
; PACKED: Uniform invocation-ID dims: x=0 y=0 z=0
define spir_kernel void @wg_8x4x2() !reqd_work_group_size !2 {
entry:
  %gid_y = call spir_func i32 @_Z13get_global_idj(i32 1)
  ret void
}

; Presence of an image argument disables packed32 X-major Y/Z uniformity.
; PACKED-LABEL: SubgroupUniformityInfo for function 'wg_16x4x2_with_image':
; PACKED: Uniform invocation-ID dims: x=0 y=0 z=0
; PACKED: [DIVERGENT]  %gid_y = call spir_func i32 @_Z13get_global_idj(i32 1)
define spir_kernel void @wg_16x4x2_with_image(target("spirv.Image", void, 1, 0, 0, 0, 0, 0, 0) %img) !reqd_work_group_size !1 {
entry:
  %gid_y = call spir_func i32 @_Z13get_global_idj(i32 1)
  ret void
}

; Non-kernel functions never get invocation-ID uniformity even with metadata.
; PACKED-LABEL: SubgroupUniformityInfo for function 'helper_func':
; PACKED: Uniform invocation-ID dims: x=0 y=0 z=0
; PACKED: [DIVERGENT]  %lid_y = call spir_func i32 @_Z12get_local_idj(i32 1)
define spir_func void @helper_func() !reqd_work_group_size !0 {
entry:
  %lid_y = call spir_func i32 @_Z12get_local_idj(i32 1)
  ret void
}

; Wide, vector, volatile, and non-32-bit element loads from invocation-ID
; globals must not be misclassified as uniform even when offset 0 maps to a
; uniform dimension (x=1, y=0, z=1).
; PORTABLE-LABEL: SubgroupUniformityInfo for function 'size_one_xz_wide_loads':
; PORTABLE: Uniform invocation-ID dims: x=1 y=0 z=1
; PORTABLE: [UNIFORM]  %scalar_x = load i32, ptr addrspace(5) %gep0
; PORTABLE: [DIVERGENT]  %vec3_gep = load <3 x i32>, ptr addrspace(5) %gep0
; PORTABLE: [DIVERGENT]  %ext_y_from_gep = extractelement <3 x i32> %vec3_gep, i32 1
; PORTABLE: [DIVERGENT]  %vec2_gep = load <2 x i32>, ptr addrspace(5) %gep0
; PORTABLE: [DIVERGENT]  %i64_gep = load i64, ptr addrspace(5) %gep0
; PORTABLE: [DIVERGENT]  %vol_vec = load volatile <3 x i32>, ptr addrspace(5) @__spirv_GlobalInvocationId
; PORTABLE: [DIVERGENT]  %ext_z_vol = extractelement <3 x i32> %vol_vec, i32 2
; PORTABLE: [DIVERGENT]  %narrow_vec = load <6 x i16>, ptr addrspace(5) @__spirv_GlobalInvocationId
; PORTABLE: [DIVERGENT]  %ext_narrow_z = extractelement <6 x i16> %narrow_vec, i32 2
define spir_kernel void @size_one_xz_wide_loads() !reqd_work_group_size !3 {
entry:
  %gep0 = getelementptr <3 x i32>, ptr addrspace(5) @__spirv_LocalInvocationId, i32 0, i32 0
  %scalar_x = load i32, ptr addrspace(5) %gep0, align 4
  %vec3_gep = load <3 x i32>, ptr addrspace(5) %gep0, align 16
  %ext_y_from_gep = extractelement <3 x i32> %vec3_gep, i32 1
  %vec2_gep = load <2 x i32>, ptr addrspace(5) %gep0, align 8
  %i64_gep = load i64, ptr addrspace(5) %gep0, align 8
  %vol_vec = load volatile <3 x i32>, ptr addrspace(5) @__spirv_GlobalInvocationId, align 16
  %ext_z_vol = extractelement <3 x i32> %vol_vec, i32 2
  %narrow_vec = load <6 x i16>, ptr addrspace(5) @__spirv_GlobalInvocationId, align 16
  %ext_narrow_z = extractelement <6 x i16> %narrow_vec, i32 2
  ret void
}

!0 = !{i32 16, i32 1, i32 1}
!1 = !{i32 16, i32 4, i32 2}
!2 = !{i32 8, i32 4, i32 2}
!3 = !{i32 1, i32 16, i32 1}
