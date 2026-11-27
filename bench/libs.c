// The C libraries the bench compares against. See libs.h.

// etcdec's include guard covers its implementation, so it has to be asked for before libs.h includes it
#define ETCDEC_IMPLEMENTATION
#include "libs.h"

// bcdec and stb_dxt keep their implementations outside the guard, so these come after libs.h to only
// get them once
#define BCDEC_IMPLEMENTATION
#include "bcdec.h"

#define STB_DXT_IMPLEMENTATION
#include "stb_dxt.h"
