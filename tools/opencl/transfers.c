// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* transfers.c: how fast OpenCL brings memory to the GPU and back, and how fast the GPU copies, reads and writes by itself: MB/s by
 * size. Small sizes show what a start and the wait for its end take, large ones the memory. The transfers' result is looked at afterwards.
 * (Apple's OpenCL has times of its own for a kernel, CL_PROFILING_COMMAND_START and END: they are wrong by a factor, on a Mac's GPU too.) */
#include <OpenCL/opencl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static const char source[] =
"kernel void copy1(global const uint *a, global uint *b) { size_t i = get_global_id(0); b[i] = a[i]; }\n"
"kernel void copy4(global const uint4 *a, global uint4 *b) { size_t i = get_global_id(0); b[i] = a[i]; }\n"
"kernel void copy16(global const uint16 *a, global uint16 *b) { size_t i = get_global_id(0); b[i] = a[i]; }\n"
"kernel void write4(global const uint4 *a, global uint4 *b) { size_t i = get_global_id(0); b[i] = (uint4)(i); }\n"
"kernel void read4(global const uint4 *a, global uint4 *b) { size_t i = get_global_id(0); uint4 s = 0; for (int k = 0; k < 16; k++) s ^= a[i * 16 + k]; if (s.x == 0x12345678) b[0] = s; }\n"
"kernel void busy(global const uint4 *a, global uint4 *b) { size_t i = get_global_id(0); float4 x = convert_float4(a[i] & 255u); for (int k = 0; k < 32; k++) x = mad(x, 0.75f, 1.0f); b[i] = as_uint4(x); }\n"
/* what a thread is told of its place, for groups that run together */
"kernel void place(global const uint *a, global uint *b) { b[get_global_id(0)] = get_group_id(0) << 12 | get_local_id(0); }\n"
"kernel void meet(global const uint *a, global uint *b, local uint *l) { size_t n = get_local_size(0), i = get_local_id(0); l[i] = get_group_id(0) << 12 | i; barrier(CLK_LOCAL_MEM_FENCE);\n"
"  uint s = l[(i + 1) % n]; barrier(CLK_LOCAL_MEM_FENCE); l[i] = s + 1; barrier(CLK_LOCAL_MEM_FENCE); b[get_global_id(0)] = l[(i + n - 1) % n]; }\n";

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }
static void check(cl_int e, const char *what) { if (e != CL_SUCCESS) { printf("%s: error %d\n", what, e); exit(1); } }

int main(void)
{
    cl_platform_id platform; cl_device_id gpu; cl_int e; char name[128] = ""; cl_uint units = 0;
    check(clGetPlatformIDs(1, &platform, NULL), "platform");
    check(clGetDeviceIDs(platform, CL_DEVICE_TYPE_GPU, 1, &gpu, NULL), "GPU");
    clGetDeviceInfo(gpu, CL_DEVICE_NAME, sizeof(name), name, NULL);
    clGetDeviceInfo(gpu, CL_DEVICE_MAX_COMPUTE_UNITS, sizeof(units), &units, NULL);
    printf("%s, %u compute units\n", name, units);
    cl_context context = clCreateContext(NULL, 1, &gpu, NULL, NULL, &e); check(e, "context");
    cl_command_queue queue = clCreateCommandQueue(context, gpu, 0, &e); check(e, "queue");
    setvbuf(stdout, NULL, _IOLBF, 0);
    const char *text = source;
    cl_program program = clCreateProgramWithSource(context, 1, &text, NULL, &e); check(e, "program");
    check(clBuildProgram(program, 1, &gpu, "", NULL, NULL), "build");

    /* first whether each thread is told its own place, with groups of many sizes, and whether threadgroup memory and barriers hold */
    {
        enum { MOST = 1 << 18 }; unsigned wrong = 0, tried = 0; unsigned *said = malloc(MOST * 4);
        cl_mem b = clCreateBuffer(context, CL_MEM_READ_WRITE, MOST * 4, NULL, &e); check(e, "buffer");
        static const char *const names[] = {"place", "meet"};
        for (unsigned which = 0; which < 2; which++) {
            cl_kernel kernel = clCreateKernel(program, names[which], &e); check(e, names[which]);
            static const size_t locals[] = {1, 3, 8, 16, 20, 32, 48, 64, 112, 128, 240, 256}, groups[] = {1, 2, 15, 16, 17, 100, 1023};
            for (unsigned i = 0; i < sizeof(locals) / sizeof(locals[0]); i++) for (unsigned k = 0; k < sizeof(groups) / sizeof(groups[0]); k++) {
                const size_t local = locals[i], global = local * groups[k]; const unsigned none = 0xffffffff;
                clSetKernelArg(kernel, 0, sizeof(b), &b); clSetKernelArg(kernel, 1, sizeof(b), &b); if (which == 1) clSetKernelArg(kernel, 2, local * 4, NULL);
                unsigned *m = clEnqueueMapBuffer(queue, b, CL_TRUE, CL_MAP_WRITE, 0, MOST * 4, 0, NULL, NULL, &e); check(e, "map");
                memset(m, 0xff, MOST * 4); clEnqueueUnmapMemObject(queue, b, m, 0, NULL, NULL);
                check(clEnqueueNDRangeKernel(queue, kernel, 1, NULL, &global, &local, 0, NULL, NULL), names[which]);
                check(clEnqueueReadBuffer(queue, b, CL_TRUE, 0, MOST * 4, said, 0, NULL, NULL), "read");
                unsigned bad = 0;
                for (size_t n = 0; n < MOST; n++) {
                    const unsigned right = n >= global ? none : (unsigned)((n / local) << 12 | n % local) + (which == 1 ? 1 : 0);
                    bad += said[n] != right;
                }
                tried++; wrong += bad != 0;
                if (bad != 0) printf("%s: groups of %zu, %zu of them: %u WRONG\n", names[which], local, groups[k], bad);
            }
            clReleaseKernel(kernel);
        }
        printf("places: %u of %u right\n", tried - wrong, tried); clReleaseMemObject(b); free(said);
    }
    static const size_t sizes[] = {4096, 65536, 1 << 20, 8 << 20, 64 << 20};
    for (unsigned i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        const size_t size = sizes[i]; const int times = size > (1 << 20) ? 4 : 32;
        unsigned char *here = malloc(size), *back = calloc(1, size); double t, took[5]; int right = 1;
        for (size_t k = 0; k < size; k++) here[k] = (unsigned char)(k * 7 + (k >> 9));
        cl_mem a = clCreateBuffer(context, CL_MEM_READ_WRITE, size, NULL, &e); check(e, "buffer");
        cl_mem b = clCreateBuffer(context, CL_MEM_READ_WRITE, size, NULL, &e); check(e, "buffer");
        #define TIMED(n, ...) do { __VA_ARGS__ clFinish(queue); t = now(); for (int k = 0; k < times; k++) { __VA_ARGS__ } took[n] = times * (double)size / (now() - t) * 1e-6; } while (0)
        TIMED(0, check(clEnqueueWriteBuffer(queue, a, CL_TRUE, 0, size, here, 0, NULL, NULL), "write"););
        TIMED(1, check(clEnqueueCopyBuffer(queue, a, b, 0, 0, size, 0, NULL, NULL), "copy"); clFinish(queue););
        TIMED(2, check(clEnqueueReadBuffer(queue, b, CL_TRUE, 0, size, back, 0, NULL, NULL), "read"););
        right = memcmp(here, back, size) == 0;
        TIMED(3, void *m = clEnqueueMapBuffer(queue, a, CL_TRUE, CL_MAP_WRITE, 0, size, 0, NULL, NULL, &e); check(e, "map"); memcpy(m, here, size);
                 clEnqueueUnmapMemObject(queue, a, m, 0, NULL, NULL); clFinish(queue););
        TIMED(4, memcpy(back, here, size); __asm__ volatile("" ::: "memory"););
        printf("%8zu bytes: write %6.0f, copy %6.0f, read %6.0f, mapped %6.0f, memcpy %6.0f MB/s%s\n", size, took[0], took[1], took[2], took[3], took[4], right ? "" : "  WRONG");
        clReleaseMemObject(a); clReleaseMemObject(b); free(here); free(back);
    }

    enum { BYTES = 64 << 20 };
    cl_mem a = clCreateBuffer(context, CL_MEM_READ_WRITE, BYTES, NULL, &e); check(e, "buffer");
    cl_mem b = clCreateBuffer(context, CL_MEM_READ_WRITE, BYTES, NULL, &e); check(e, "buffer");
    static const struct { const char *name; size_t each; } kernels[] = {{"copy1", 4}, {"copy4", 16}, {"copy16", 64}, {"write4", 16}, {"read4", 256}, {"busy", 16}};
    unsigned *words = clEnqueueMapBuffer(queue, a, CL_TRUE, CL_MAP_WRITE, 0, BYTES, 0, NULL, NULL, &e); check(e, "map");
    for (unsigned k = 0; k < BYTES / 4; k++) words[k] = k * 2654435761u;
    clEnqueueUnmapMemObject(queue, a, words, 0, NULL, NULL);
    for (unsigned i = 0; i < sizeof(kernels) / sizeof(kernels[0]); i++) {
        cl_kernel kernel = clCreateKernel(program, kernels[i].name, &e); check(e, kernels[i].name);
        clSetKernelArg(kernel, 0, sizeof(a), &a); clSetKernelArg(kernel, 1, sizeof(b), &b);
        for (size_t local = 16; local <= 256; local *= 4) {
            const size_t global = BYTES / kernels[i].each; double whole = 1e9;
            for (int k = 0; k < 4; k++) {
                const double t = now();
                check(clEnqueueNDRangeKernel(queue, kernel, 1, NULL, &global, &local, 0, NULL, NULL), "kernel"); clFinish(queue);
                const double took = now() - t; whole = took < whole ? took : whole;
            }
            int right = 1;
            if (i < 3) { // a copy: the same, and gone before the next
                unsigned *m = clEnqueueMapBuffer(queue, b, CL_TRUE, CL_MAP_WRITE, 0, BYTES, 0, NULL, NULL, &e); check(e, "map");
                for (unsigned k = 0; k < BYTES / 4; k++) right &= m[k] == k * 2654435761u;
                memset(m, 0, BYTES); clEnqueueUnmapMemObject(queue, b, m, 0, NULL, NULL); clFinish(queue);
            }
            printf("%-6s groups of %3zu: %6.0f MB/s%s\n", kernels[i].name, local, BYTES / whole * 1e-6, right ? "" : "  WRONG");
        }
        clReleaseKernel(kernel);
    }
    return 0;
}
