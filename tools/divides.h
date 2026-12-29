// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// What tools/divides.metal calculates on the GPU and tools/divides.m on the CPU: divisions of whole numbers whose dividend the compiler knows to be small, one of
// them after the other too, with divisors that it knows and that it does not (divide_small() in compiler/sharing.c)
static inline uint32_t mixed(uint32_t x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; return x ^ x >> 16; }

static inline uint32_t divided(uint32_t p, uint32_t salt, int32_t a, int32_t b, int32_t c)
{
	const uint32_t x = mixed(p * 0x9e3779b9u + salt), y = mixed(x + 0x7f4a7c15u), z = mixed(y + p);
	const uint32_t n = x & 0xffffffu, few = y >> 13;                /* below 2^24 and 2^19 */
	const uint32_t d = (z >> (y & 31)) | 1u;                        /* of all sizes */
	const int32_t e = (int32_t)((y >> (x >> 27)) | 1u) * ((z & 1) != 0 ? -1 : 1);
	uint32_t r = n / d + 31 * (n % d) + 7 * (few / d) + 11 * (few % d);
	r = r * 33 + (uint32_t)((int32_t)n / e) + 5 * (uint32_t)((int32_t)n % e);
	r = r * 33 + n / 3 + n % 3 + n / 7 * 3 + n % 10 * 5 + few / 100 + few % 641 + n / 16777213u + n % 5000011u + few / 5;
	const int32_t q = (int32_t)n / a, s = q / b, t = q % c;         /* as a kernel finds a row, a column and a channel, with signs that nobody knows */
	r = r * 33 + (uint32_t)s + 3 * (uint32_t)t + 5 * (uint32_t)(s % c) + 7 * (uint32_t)(q / 7) + 9 * (uint32_t)(q % 7);
	/* a dividend just below a multiple, and one that is it: where the quotient changes */
	const uint32_t k = d & 0xfffu, many = (n >> 12) * (k | 1u);
	return r * 33 + many / (k | 1u) + 3 * ((many + k) / (k | 1u)) + 5 * (many % (k | 1u));
}

/* and of a thread's place */
static inline uint32_t place_divided(uint32_t p, int32_t a, int32_t b, int32_t c)
{
	const int32_t id = (int32_t)p, all = a * b, patch = id / all, rest = id % all;
	return p / (uint32_t)c + 3 * (p % (uint32_t)c) + 5 * (uint32_t)(patch / c) + 7 * (uint32_t)(patch % c) + 11 * (uint32_t)(rest / b) + 13 * (uint32_t)(rest % b) + 17 * (p / 7) + 19 * (p % 1000);
}
