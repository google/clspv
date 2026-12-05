// RUN: rm -f %t.spv
// RUN: not clspv %target -o %t.spv %s %s2 2>&1 | FileCheck %s
// RUN: not spirv-dis %t.spv 2>&1 | FileCheck %s --check-prefix=NOFILE
// RUN: not clspv %target -o %t.spv %s %s2 %s2 2>&1 | FileCheck %s
// RUN: not spirv-dis %t.spv 2>&1 | FileCheck %s --check-prefix=NOFILE

// CHECK: error: Linking globals named 'bar': symbol multiply defined!
// NOFILE: error: file does not exist

void bar(global uint *dst, global uint *src);

void bar(global uint *dst, global uint *src) {
    dst[0] = src[0];
}

kernel void foo(global uint *dst, global uint *src) {
    bar(dst, src);
}
