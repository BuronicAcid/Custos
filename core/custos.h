#ifndef CUSTOS_CORE_H
#define CUSTOS_CORE_H
#ifdef __cplusplus
extern "C" {
#endif
/* Inputs are borrowed, NUL-terminated UTF-8 strings. The caller owns
 * the JSON response and must release it exactly once with custos_free. */
char *custos_request(const char *library_path, const char *json_request);
void custos_free(char *response);
#ifdef __cplusplus
}
#endif
#endif /* CUSTOS_CORE_H */
