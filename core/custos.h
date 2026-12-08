#pragma once
#ifdef __cplusplus
extern "C" {
#endif
char *custos_request(const char *library_path, const char *json_request);
void custos_free(char *response);
#ifdef __cplusplus
}
#endif
