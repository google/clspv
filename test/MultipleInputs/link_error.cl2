void bar(global uint *dst, global uint *src);

void bar(global uint *dst, global uint *src) {
    dst[0] = src[0] + 1;
}
