#pragma once

#include <stddef.h>
#include <stdint.h>

void phone_image_frame(uint8_t phase, const uint8_t *data, size_t length);
void phone_image_cancel(void);
