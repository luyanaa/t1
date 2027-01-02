/* fw_util.c - freestanding string/memory utilities for the T1 OS firmware.
 * Original implementation; no libc.  gcc emits calls to memcpy/memset
 * even in freestanding mode, so they live here. */
typedef unsigned long u64;
typedef unsigned int u32;
typedef unsigned long size_t;

/* Uncached-fetch cost fact (round-63 bench evidence): instruction
 * fetches in the RED IO window cost ~15ns sim time each regardless of
 * cache, so loop trip count dominates firmware wall time.  These
 * word-wise loops cut trip counts 8x for aligned runs. */
void *memset(void *d, int c, size_t n)
{
	unsigned char *p = d;
	while (n && ((unsigned long)p & 7)) { *p++ = (unsigned char)c; n--; }
	if (n >= 8) {
		u64 c8 = (unsigned char)c * 0x0101010101010101UL;
		u64 *q = (u64 *)p;
		size_t words = n >> 3;
		n &= 7;
		p = (unsigned char *)(q + words);
		while (words--) *q++ = c8;
	}
	while (n--) *p++ = (unsigned char)c;
	return d;
}

void *memcpy(void *d, const void *s, size_t n)
{
	unsigned char *dp = d;
	const unsigned char *sp = s;
	if ((((unsigned long)dp ^ (unsigned long)sp) & 7) == 0) {
		while (n && ((unsigned long)dp & 7)) { *dp++ = *sp++; n--; }
		if (n >= 8) {
			u64 *dq = (u64 *)dp;
			const u64 *sq = (const u64 *)sp;
			size_t words = n >> 3;
			n &= 7;
			dp = (unsigned char *)(dq + words);
			sp = (const unsigned char *)(sq + words);
			while (words--) *dq++ = *sq++;
		}
	}
	while (n--) *dp++ = *sp++;
	return d;
}

size_t strlen(const char *s)
{
	size_t n = 0;
	while (s[n]) n++;
	return n;
}

int strcmp(const char *a, const char *b)
{
	while (*a && (*a == *b)) { a++; b++; }
	return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

int strncmp(const char *a, const char *b, size_t n)
{
	while (n && *a && (*a == *b)) { a++; b++; n--; }
	if (!n) return 0;
	return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

char *strcpy(char *d, const char *s)
{
	char *r = d;
	while ((*d++ = *s++)) ;
	return r;
}
