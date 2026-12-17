#include "veyo_crm_bridge.h"

bool veyo_crm_backend_is_available(void) {
    return false;
}

veyo_crm_status_t veyo_crm_decoder_open(
    const char *file_path,
    veyo_crm_decoder_ref *out_decoder,
    veyo_crm_frame_info_t *out_info
) {
    (void)file_path;
    if (out_decoder) {
        *out_decoder = NULL;
    }
    if (out_info) {
        out_info->width = 0;
        out_info->height = 0;
        out_info->bit_depth = 0;
        out_info->nominal_fps = 0.0;
        out_info->frame_count = 0;
    }
    return VEYO_CRM_STATUS_UNAVAILABLE;
}

veyo_crm_status_t veyo_crm_decoder_decode_rgba16h(
    veyo_crm_decoder_ref decoder,
    uint64_t frame_index,
    void *rgba16f_buffer,
    size_t buffer_byte_size
) {
    (void)decoder;
    (void)frame_index;
    (void)rgba16f_buffer;
    (void)buffer_byte_size;
    return VEYO_CRM_STATUS_UNAVAILABLE;
}

void veyo_crm_decoder_close(veyo_crm_decoder_ref decoder) {
    (void)decoder;
}
