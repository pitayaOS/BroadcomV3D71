// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// blocks.c: blocks [<side, 480>] [<times, 5>]: the kernels of blocks.cl (tools/blocks.py), which lies beside it: the product of two matrices of so many numbers a side, which is a multiple of 32.
// A line for each: the shortest of all times in ms, from clFlush() to the end, nanoseconds a thread, and whether the product is the CPU's. The last line is "blocks: ok", or FAILED.
// To be run with two versions of the plug-in, to compare them.
#include <OpenCL/opencl.h>
#include <libgen.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

int main(int argc, char **argv)
{
    const int side = argc > 1 ? atoi(argv[1]) / 32 * 32 : 480, times = argc > 2 ? atoi(argv[2]) : 5;
    char path[1200]; snprintf(path, sizeof(path), "%s/blocks.cl", dirname(argv[0]));
    static char text[1 << 18]; FILE *f = fopen(path, "r");
    if (f == NULL || side < 32) { printf("blocks: FAILED: no %s\n", path); return 1; }
    fread(text, 1, sizeof(text) - 1, f); fclose(f);
    cl_platform_id platform; cl_device_id device; cl_int e = clGetPlatformIDs(1, &platform, NULL);
    if (e != 0 || clGetDeviceIDs(platform, CL_DEVICE_TYPE_GPU, 1, &device, NULL) != 0) { puts("blocks: FAILED: no GPU for OpenCL"); return 1; }
    char name[256]; clGetDeviceInfo(device, CL_DEVICE_NAME, sizeof(name), name, NULL);
    cl_context context = clCreateContext(NULL, 1, &device, NULL, NULL, &e); cl_command_queue queue = clCreateCommandQueue(context, device, 0, &e);
    const char *source = text; cl_program program = clCreateProgramWithSource(context, 1, &source, NULL, &e);
    if (clBuildProgram(program, 1, &device, "", NULL, NULL) != 0) {
        static char why[9000]; clGetProgramBuildInfo(program, device, CL_PROGRAM_BUILD_LOG, sizeof(why), why, NULL); printf("%s\nblocks: FAILED: not built\n", why); return 1;
    }
    const size_t numbers = (size_t)side * side, bytes = numbers * 4; float *in = malloc(bytes), *want = calloc(numbers, 4), *got = malloc(bytes);
    for (size_t i = 0; i < numbers; i++) in[i] = (float)(i * 7 % 13) - 6; // small whole numbers: every sum is exact
    for (int i = 0; i < side; i++) {
        memcpy(want + (size_t)i * side, in, (size_t)side * 4); // the bias: the first row
        for (int z = 0; z < side; z++) for (int j = 0; j < side; j++) want[i * side + j] += in[i * side + z] * in[z * side + j];
    }
    cl_mem a = clCreateBuffer(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, bytes, in, &e), to = clCreateBuffer(context, CL_MEM_READ_WRITE, bytes, NULL, &e);
    cl_kernel kernels[32]; cl_uint count = 0; clCreateKernelsInProgram(program, 32, kernels, &count);
    printf("on %s, %d x %d x %d, V3DALLOW %s\n%-20s %10s %14s\n", name, side, side, side, getenv("V3DALLOW") ?: "not set", "", "ms", "ns a thread");
    const size_t global[2] = {(size_t)side, (size_t)side / 8}, local[2] = {32, 4}; int wrong = count == 0;
    for (cl_uint k = 0; k < count; k++) {
        char what[64]; clGetKernelInfo(kernels[k], CL_KERNEL_FUNCTION_NAME, sizeof(what), what, NULL);
        for (cl_uint i = 0; i < 3; i++) clSetKernelArg(kernels[k], i, sizeof(a), &a);
        clSetKernelArg(kernels[k], 3, sizeof(to), &to); for (cl_uint i = 4; i < 7; i++) clSetKernelArg(kernels[k], i, 4, &side);
        double least = 1e30; e = 0;
        for (int t = 0; t < times + 3; t++) { // (the first ones may still be the program for any arguments)
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            e |= clEnqueueNDRangeKernel(queue, kernels[k], 2, NULL, global, local, 0, NULL, NULL); e |= clFinish(queue);
            const double took = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6; least = took < least ? took : least;
        }
        memset(got, 0, bytes); e |= clEnqueueReadBuffer(queue, to, CL_TRUE, 0, bytes, got, 0, NULL, NULL);
        const int bad = e != 0 || memcmp(got, want, bytes) != 0; wrong += bad;
        printf("%-20s %10.3f %14.1f%s\n", what, least, least * 1e6 / (double)(global[0] * global[1]), bad ? "  WRONG" : "");
    }
    printf(wrong == 0 ? "blocks: ok, %u kernels\n" : "blocks: FAILED\n", count);
    return wrong != 0;
}
