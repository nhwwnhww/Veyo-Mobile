#ifndef VEYO_CRM_BRIDGE_H
#define VEYO_CRM_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct veyo_crm_decoder_opaque *veyo_crm_decoder_ref;

typedef enum {
    VEYO_CRM_STATUS_OK = 0,
    VEYO_CRM_STATUS_UNAVAILABLE = 1,
    VEYO_CRM_STATUS_INVALID_ARGUMENT = 2,
    VEYO_CRM_STATUS_IO_ERROR = 3,
    VEYO_CRM_STATUS_DECODE_ERROR = 4
} veyo_crm_status_t;

typedef struct {
    uint32_t width;
    uint32_t height;
    uint32_t bit_depth;
    double nominal_fps;
    uint64_t frame_count;
} veyo_crm_frame_info_t;

/// Returns true only when a native Canon Cinema RAW Light decoder library is linked.
bool veyo_crm_backend_is_available(void);

/// Opens a `.CRM` file from a filesystem path for frame-by-frame linear/Log RGBA16F decoding.
veyo_crm_status_t veyo_crm_decoder_open(
    const char *file_path,
    veyo_crm_decoder_ref *out_decoder,
    veyo_crm_frame_info_t *out_info
);

/// Decodes `frame_index` into caller-provided `rgba16f_buffer` (width * height * 8 bytes).
veyo_crm_status_t veyo_crm_decoder_decode_rgba16h(
    veyo_crm_decoder_ref decoder,
    uint64_t frame_index,
    void *rgba16f_buffer,
    size_t buffer_byte_size
);

/// Releases all native decoder resources.
void veyo_crm_decoder_close(veyo_crm_decoder_ref decoder);

#ifdef __cplusplus
}
#endif

#endif /* VEYO_CRM_BRIDGE_H */
