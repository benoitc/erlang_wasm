/* The memory NIF's grow_stage and grow_unstage syscalls: a PROT_NONE
 * reservation, then MAP_FIXED read-write over the first N bytes, then back
 * to PROT_NONE. Median and max of 9 per size. */
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e6+t.tv_nsec/1e3;}
static int cmp(const void*a,const void*b){double x=*(double*)a,y=*(double*)b;return x<y?-1:x>y;}
int main(void){
  size_t res = (size_t)8 << 30;
  for (size_t n = 65536; n <= ((size_t)4 << 30); n *= 16) {
    double s[9], u[9];
    for (int i = 0; i < 9; i++) {
      char *b = mmap(NULL, res, PROT_NONE, MAP_PRIVATE|MAP_ANONYMOUS|MAP_NORESERVE, -1, 0);
      double t0 = now();
      if (mmap(b, n, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS|MAP_FIXED|MAP_NORESERVE, -1, 0) == MAP_FAILED) return 1;
      double t1 = now();
      if (mmap(b, n, PROT_NONE, MAP_PRIVATE|MAP_ANONYMOUS|MAP_FIXED|MAP_NORESERVE, -1, 0) == MAP_FAILED) return 2;
      double t2 = now();
      s[i] = t1 - t0; u[i] = t2 - t1; munmap(b, res);
    }
    qsort(s, 9, sizeof *s, cmp); qsort(u, 9, sizeof *u, cmp);
    printf("%zu KiB: stage med %.1f us max %.1f, unstage med %.1f us max %.1f\n", n >> 10, s[4], s[8], u[4], u[8]);
  }
  return 0;
}
