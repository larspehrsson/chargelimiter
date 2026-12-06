#include "smc_shim.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <string.h>

#define KERNEL_INDEX_SMC 2

#define SMC_CMD_READ_BYTES    5
#define SMC_CMD_WRITE_BYTES   6
#define SMC_CMD_READ_KEYINFO  9

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    UInt16 release;
} SMCKeyData_vers_t;

typedef struct {
    UInt16 version;
    UInt16 length;
    UInt32 cpuPLimit;
    UInt32 gpuPLimit;
    UInt32 memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef unsigned char SMCBytes_t[32];

typedef struct {
    UInt32 key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    UInt32 data32;
    SMCBytes_t bytes;
} SMCKeyData_t;

static UInt32 str_to_key(const char *str) {
    return (UInt32)((((UInt32)(unsigned char)str[0]) << 24) |
                    (((UInt32)(unsigned char)str[1]) << 16) |
                    (((UInt32)(unsigned char)str[2]) << 8) |
                    ((UInt32)(unsigned char)str[3]));
}

static kern_return_t smc_open(io_connect_t *conn) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) return KERN_FAILURE;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, conn);
    IOObjectRelease(service);
    return kr;
}

static kern_return_t smc_close(io_connect_t conn) {
    return IOServiceClose(conn);
}

static kern_return_t smc_call(io_connect_t conn, SMCKeyData_t *input, SMCKeyData_t *output) {
    size_t structSize = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, input, structSize, output, &structSize);
}

kern_return_t smc_read_key_info_size(const char* key, uint32_t* dataSizeOut) {
    if (!key || !dataSizeOut) return kIOReturnBadArgument;

    io_connect_t conn = 0;
    kern_return_t kr = smc_open(&conn);
    if (kr != KERN_SUCCESS) return kr;

    SMCKeyData_t input; memset(&input, 0, sizeof(input));
    SMCKeyData_t output; memset(&output, 0, sizeof(output));

    input.key = str_to_key(key);
    input.data8 = SMC_CMD_READ_KEYINFO;
    kr = smc_call(conn, &input, &output);
    if (kr != KERN_SUCCESS || output.result != 0) {
        smc_close(conn);
        return kIOReturnError;
    }

    *dataSizeOut = output.keyInfo.dataSize;
    smc_close(conn);
    return KERN_SUCCESS;
}

kern_return_t smc_write_key(const char* key, const unsigned char* bytes, uint32_t dataSize) {
    if (!key || !bytes || dataSize == 0 || dataSize > 32) return kIOReturnBadArgument;

    io_connect_t conn = 0;
    kern_return_t kr = smc_open(&conn);
    if (kr != KERN_SUCCESS) return kr;

    SMCKeyData_t input; memset(&input, 0, sizeof(input));
    SMCKeyData_t output; memset(&output, 0, sizeof(output));

    input.key = str_to_key(key);
    input.data8 = SMC_CMD_READ_KEYINFO;
    kr = smc_call(conn, &input, &output);
    if (kr != KERN_SUCCESS || output.result != 0) {
        smc_close(conn);
        return kIOReturnError;
    }

    SMCKeyData_keyInfo_t keyInfo = output.keyInfo;
    if (keyInfo.dataSize != dataSize) {
        smc_close(conn);
        return kIOReturnBadArgument;
    }

    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = str_to_key(key);
    input.data8 = SMC_CMD_WRITE_BYTES;
    input.keyInfo = keyInfo;
    memcpy(input.bytes, bytes, dataSize);

    kr = smc_call(conn, &input, &output);
    smc_close(conn);
    if (kr != KERN_SUCCESS || output.result != 0) {
        if (output.result != 0) {
            return (kern_return_t)output.result;
        }
        return kr;
    }
    return KERN_SUCCESS;
}

