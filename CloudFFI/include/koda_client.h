// Koda Cloud's client (koda-cloud/client), called with JSON: see that crate's README.
#include <stddef.h>
#include <stdint.h>

// Answers one call; free the answer with koda_free.
uint8_t *koda_call(const uint8_t *request, size_t len, size_t *out_len);
void koda_free(uint8_t *ptr, size_t len);
