#ifndef SMC_SHIM_H
#define SMC_SHIM_H

#include <stdint.h>
#include <IOKit/IOKitLib.h>

#ifdef __cplusplus
extern "C" {
#endif

// Reads key info and returns KERN_SUCCESS with dataSize set when present.
kern_return_t smc_read_key_info_size(const char* key, uint32_t* dataSizeOut);

// Writes raw bytes to the given key; returns kern_return_t.
kern_return_t smc_write_key(const char* key, const unsigned char* bytes, uint32_t dataSize);

#ifdef __cplusplus
}
#endif

#endif // SMC_SHIM_H

