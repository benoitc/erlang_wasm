#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e6+t.tv_nsec/1e3;}
int main(void){
  for (size_t mb = 4; mb <= 64; mb *= 2) {
    /* grown by doubling with realloc, as the stack is, then touched */
    size_t cap = 4096; char *p = malloc(cap);
    while (cap < mb << 20) { cap *= 2; p = realloc(p, cap); }
    memset(p, 1, cap);
    double t0 = now(); free(p); double t1 = now();
    printf("%zu MB: free %.0f us\n", mb, t1 - t0);
  }
  return 0;
}
