#define ACCELERATE_NEW_LAPACK
#include "JacketResearch.h"
#include <Accelerate/Accelerate.h>

// Swift imports the legacy LAPACK ABI by default. Keep the modern ABI and
// column-major details here, with the same LP64 configuration as Refine.cpp.
int jacketSolveFIR(double *a, double *b, int rows, int cols, double *work, int capacity) {
    if (!a || !b || !work || rows < cols || cols <= 0 || capacity < 2 * cols) return 0;
    __LAPACK_int m = rows, n = cols, nrhs = 1, lwork = capacity, info = 0;
    char trans = 'N';
    dgels_(&trans, &m, &n, &nrhs, a, &m, b, &m, work, &lwork, &info);
    return info == 0;
}
