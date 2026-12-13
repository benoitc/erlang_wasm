/* remap_now's pattern: a populated region remapped with MAP_FIXED in one
 * call, against chunks of 64 MiB, while another thread faults fresh pages
 * in, as an allocator does. Reports the remap time and that thread's
 * longest single fault-in. */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e6+t.tv_nsec/1e3;}
static volatile int stop; static double worst;
static void *faulter(void *a) {
  (void)a;
  while (!stop) {
    double t0 = now();
    char *p = mmap(NULL, 1 << 16, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0);
    p[0] = 1; munmap(p, 1 << 16);
    double d = now() - t0; if (d > worst) worst = d;
  }
  return NULL;
}
static void one(size_t n, size_t chunk) {
  char *b = mmap(NULL, n, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS|MAP_NORESERVE, -1, 0);
  memset(b, 1, n);
  pthread_t t; stop = 0; worst = 0; pthread_create(&t, NULL, faulter, NULL);
  struct timespec w = {0, 20000000}; nanosleep(&w, NULL);
  double quiet = worst; worst = 0;
  double t0 = now();
  for (size_t o = 0; o < n; o += chunk)
    mmap(b + o, chunk < n - o ? chunk : n - o, PROT_READ|PROT_WRITE,
         MAP_PRIVATE|MAP_ANONYMOUS|MAP_FIXED|MAP_NORESERVE, -1, 0);
  double t1 = now();
  stop = 1; pthread_join(t, NULL);
  printf("%zu MiB, chunk %zu MiB: remap %.0f us, faulter worst %.0f us (quiet %.0f)\n",
         n >> 20, chunk >> 20, t1 - t0, worst, quiet);
  munmap(b, n);
}
int main(void) {
  for (int r = 0; r < 3; r++)
    for (size_t c = 4; c <= 256; c *= 4) one((size_t)2 << 30, c << 20);
  for (int r = 0; r < 3; r++) one((size_t)2 << 30, (size_t)2 << 30);
  return 0;
}
