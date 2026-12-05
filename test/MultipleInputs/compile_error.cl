// RUN: rm -f %t.spv
// RUN: not clspv %target -o %t.spv %s %s2 2>&1 | FileCheck %s
// RUN: not spirv-dis %t.spv 2>&1 | FileCheck %s --check-prefix=NOFILE

// CHECK: error: unknown type name 'unknown_type'
// NOFILE: error: file does not exist

kernel void foo(global uint *dst) {
    dst[0] = 0;
}
