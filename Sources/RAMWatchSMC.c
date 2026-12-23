#include <IOKit/IOKitLib.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

// Read-only AppleSMC user client messages. The firmware uses fixed-size packets.
typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} SMCVersion;

typedef struct {
    uint16_t version, length;
    uint32_t cpu, gpu, memory;
} SMCLimits;

typedef struct {
    uint32_t size, type;
    uint8_t attributes;
} SMCKeyInfo;

typedef struct {
    uint32_t key;
    SMCVersion version;
    SMCLimits limits;
    SMCKeyInfo info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t data[32];
} SMCPacket;

_Static_assert(sizeof(SMCPacket) == 80, "Unexpected AppleSMC packet layout");

io_connect_t ramwatch_smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t connection = 0;
    kern_return_t status = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    return status == KERN_SUCCESS ? connection : 0;
}

void ramwatch_smc_close(io_connect_t connection) {
    IOServiceClose(connection);
}

static int smc_read(io_connect_t connection, SMCPacket *input, SMCPacket *output) {
    size_t length = sizeof(*output);
    return IOConnectCallStructMethod(connection, 2, input, sizeof(*input), output, &length) == KERN_SUCCESS
        && length == sizeof(*output) && output->result == 0;
}

double ramwatch_smc_read(io_connect_t connection, const char *key) {
    if (!connection || strlen(key) != 4) return NAN;
    uint32_t code = 0;
    for (int i = 0; i < 4; i++) code = (code << 8) | (uint8_t)key[i];

    SMCPacket request = {.key = code, .command = 9};
    SMCPacket response = {0};
    if (!smc_read(connection, &request, &response)) return NAN;
    SMCKeyInfo info = response.info;
    if (!info.size || info.size > sizeof(response.data)) return NAN;
    request.command = 5;
    request.info.size = info.size;
    memset(&response, 0, sizeof(response));
    if (!smc_read(connection, &request, &response)) return NAN;

    switch (info.type) {
    case 0x666c7420: { // flt, native little-endian IEEE float
        if (info.size != 4) return NAN;
        float value;
        memcpy(&value, response.data, sizeof(value));
        return value;
    }
    case 0x73703738: // sp78, signed big-endian 8.8 fixed point
        return info.size == 2 ? (int16_t)((response.data[0] << 8) | response.data[1]) / 256.0 : NAN;
    case 0x66706532: // fpe2, unsigned big-endian fixed point
        return info.size == 2 ? ((response.data[0] << 8) | response.data[1]) / 4.0 : NAN;
    default:
        return NAN;
    }
}
