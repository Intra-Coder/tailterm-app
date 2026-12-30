#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

void vnc_clear(void *bytes, size_t count);
bool vnc_encrypt(const uint8_t key[8], const uint8_t challenge[16], uint8_t response[16]);
