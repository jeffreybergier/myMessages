#include "mm_core.h"
#include <curl/curl.h>
#include <openssl/sha.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

struct mm_cancel {
  pthread_mutex_t lock;
  pthread_cond_t condition;
  int value;
};
typedef struct { char *data; size_t size; int failed; } mm_buffer;

void mm_error_set(mm_error *error, int code, const char *message)
{
  if (!error) return;
  error->code = code;
  snprintf(error->message, sizeof(error->message), "%s", message);
}
void mm_free(void *value) { free(value); }
int mm_initialize(void) { return curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK; }
mm_cancel *mm_cancel_new(void)
{
  mm_cancel *cancel = calloc(1, sizeof(*cancel));
  if (cancel && pthread_mutex_init(&cancel->lock, NULL)) {
    free(cancel); return NULL;
  }
  if (cancel && pthread_cond_init(&cancel->condition, NULL)) {
    pthread_mutex_destroy(&cancel->lock); free(cancel); return NULL;
  }
  return cancel;
}
void mm_cancel_set(mm_cancel *cancel, int value)
{
  if (!cancel) return;
  pthread_mutex_lock(&cancel->lock); cancel->value = value;
  pthread_cond_broadcast(&cancel->condition);
  pthread_mutex_unlock(&cancel->lock);
}
int mm_cancelled(mm_cancel *cancel)
{
  int value;
  if (!cancel) return 0;
  pthread_mutex_lock(&cancel->lock); value = cancel->value;
  pthread_mutex_unlock(&cancel->lock);
  return value;
}
int mm_cancel_wait(mm_cancel *cancel, unsigned milliseconds)
{
  struct timeval now;
  struct timespec until;
  int value, result = 0;
  if (!cancel) return 1;
  gettimeofday(&now, NULL);
  until.tv_sec = now.tv_sec + milliseconds / 1000;
  until.tv_nsec = now.tv_usec * 1000 + (milliseconds % 1000) * 1000000L;
  until.tv_sec += until.tv_nsec / 1000000000L;
  until.tv_nsec %= 1000000000L;
  pthread_mutex_lock(&cancel->lock);
  while (!cancel->value && !result)
    result = pthread_cond_timedwait(&cancel->condition, &cancel->lock, &until);
  value = cancel->value;
  pthread_mutex_unlock(&cancel->lock);
  return value;
}
void mm_cancel_free(mm_cancel *cancel)
{
  if (cancel) {
    pthread_cond_destroy(&cancel->condition);
    pthread_mutex_destroy(&cancel->lock); free(cancel);
  }
}
void mm_endpoint_key(const char *url, char output[65])
{
  unsigned char hash[SHA256_DIGEST_LENGTH];
  size_t i;
  SHA256((const unsigned char *)url, strlen(url), hash);
  for (i = 0; i < sizeof(hash); i++) snprintf(output + i * 2, 3, "%02x", hash[i]);
}

int mm_validate_connection(const mm_connection *connection, mm_error *error)
{
  CURLU *url;
  char *scheme = NULL, *host = NULL, *path = NULL, *part = NULL;
  int valid = 0;
  size_t i;
  if (!connection || !connection->url || !connection->token ||
      strlen(connection->url) > 2048 || strlen(connection->token) != 64) {
    mm_error_set(error, 1, "Enter a server origin and its 64-character token.");
    return 0;
  }
  for (i = 0; i < 64; i++) {
    char c = connection->token[i];
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
          (c >= 'A' && c <= 'F'))) {
      mm_error_set(error, 1, "The token must contain exactly 64 hex characters.");
      return 0;
    }
  }
  url = curl_url();
  if (!url) { mm_error_set(error, 1, "Not enough memory."); return 0; }
  if (curl_url_set(url, CURLUPART_URL, connection->url, 0) != CURLUE_OK ||
      curl_url_get(url, CURLUPART_SCHEME, &scheme, 0) != CURLUE_OK ||
      curl_url_get(url, CURLUPART_HOST, &host, 0) != CURLUE_OK ||
      curl_url_get(url, CURLUPART_PATH, &path, 0) != CURLUE_OK) goto done;
  if (strcmp(path, "/")) goto done;
  if (curl_url_get(url, CURLUPART_USER, &part, 0) == CURLUE_OK) goto done;
  if (curl_url_get(url, CURLUPART_PASSWORD, &part, 0) == CURLUE_OK) goto done;
  if (curl_url_get(url, CURLUPART_QUERY, &part, 0) == CURLUE_OK) goto done;
  if (curl_url_get(url, CURLUPART_FRAGMENT, &part, 0) == CURLUE_OK) goto done;
  if (!strcmp(scheme, "https")) valid = 1;
  else if (!strcmp(scheme, "http") &&
           (!strcmp(host, "127.0.0.1") || !strcmp(host, "[::1]"))) valid = 1;
 done:
  curl_free(scheme); curl_free(host); curl_free(path); curl_free(part);
  curl_url_cleanup(url);
  if (!valid) mm_error_set(error, 1,
    "Use an HTTPS origin, or http://127.0.0.1:port through an SSH tunnel.");
  return valid;
}

static size_t receive_data(char *data, size_t size, size_t count, void *context)
{
  mm_buffer *buffer = context;
  size_t bytes;
  char *next;
  if (size && count > (8U * 1024U * 1024U) / size) return 0;
  bytes = size * count;
  if (bytes > 8U * 1024U * 1024U - buffer->size) {
    buffer->failed = 1; return 0;
  }
  next = realloc(buffer->data, buffer->size + bytes + 1);
  if (!next) { buffer->failed = 1; return 0; }
  buffer->data = next;
  memcpy(next + buffer->size, data, bytes);
  buffer->size += bytes; next[buffer->size] = 0;
  return bytes;
}
static int progress(void *context, curl_off_t a, curl_off_t b,
                    curl_off_t c, curl_off_t d)
{
  (void)a; (void)b; (void)c; (void)d;
  return mm_cancelled(context);
}
static char *request_bytes(const mm_connection *connection, const char *path,
                      const char *body, size_t *length_out, mm_error *error)
{
  CURL *curl;
  CURLcode result;
  struct curl_slist *headers = NULL;
  char url[2304], auth[96];
  mm_buffer buffer = { NULL, 0, 0 };
  long status = 0;
  size_t length;
  if (!mm_validate_connection(connection, error)) return NULL;
  if (mm_cancelled(connection->cancel)) {
    mm_error_set(error, 2, "Sync cancelled. Cached messages remain available."); return NULL;
  }
  length = strlen(connection->url);
  if (length && connection->url[length - 1] == '/') length--;
  if (snprintf(url, sizeof(url), "%.*s%s", (int)length, connection->url, path) >= (int)sizeof(url)) {
    mm_error_set(error, 1, "Server URL is too long."); return NULL;
  }
  curl = curl_easy_init();
  if (!curl) { mm_error_set(error, 1, "Unable to initialize networking."); return NULL; }
  snprintf(auth, sizeof(auth), "Authorization: Bearer %s", connection->token);
  headers = curl_slist_append(NULL, auth);
  if (!headers) { curl_easy_cleanup(curl); mm_error_set(error, 1, "Not enough memory."); return NULL; }
  if (body) {
    struct curl_slist *next = curl_slist_append(headers,
      "Content-Type: application/json");
    if (!next) { curl_slist_free_all(headers); curl_easy_cleanup(curl);
      mm_error_set(error, 1, "Not enough memory."); return NULL; }
    headers = next;
    curl_easy_setopt(curl, CURLOPT_POSTFIELDS, body);
    curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, (long)strlen(body));
  }
  curl_easy_setopt(curl, CURLOPT_URL, url);
  curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);
  curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, receive_data);
  curl_easy_setopt(curl, CURLOPT_WRITEDATA, &buffer);
  curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 5L);
  curl_easy_setopt(curl, CURLOPT_TIMEOUT, 20L);
  curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
  curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 0L);
  curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "http,https");
  curl_easy_setopt(curl, CURLOPT_NOPROXY, "*");
  curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 1L);
  curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 2L);
  if (connection->ca_file && connection->ca_file[0])
    curl_easy_setopt(curl, CURLOPT_CAINFO, connection->ca_file);
  curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, progress);
  curl_easy_setopt(curl, CURLOPT_XFERINFODATA, connection->cancel);
  curl_easy_setopt(curl, CURLOPT_NOPROGRESS, 0L);
  result = curl_easy_perform(curl);
  curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
  curl_slist_free_all(headers); curl_easy_cleanup(curl);
  if (result != CURLE_OK || status != 200 || !buffer.data) {
    const char *message = "Offline: server unavailable. Your downloaded messages are safe.";
    if (mm_cancelled(connection->cancel)) message = "Sync cancelled. Cached messages remain available.";
    else if (buffer.failed) message = "The server response exceeded the safe size limit.";
    else if (status == 401 || status == 403) message = "Authentication failed. Check the server token in Settings.";
    else if (status == 400 || status == 413 || status == 422) message = "The server rejected this request. Review the operation in Outbox.";
    else if (status == 409) message = "Operation identity conflict. Inspect Outbox; do not blindly retry.";
    else if (status == 503) message = "The requested server service is unavailable. Cached messages remain available.";
    else if (result == CURLE_PEER_FAILED_VERIFICATION) message = "The server certificate could not be verified.";
    else if (status >= 300 && status < 400) message = "Server redirects are not allowed. Check the configured origin.";
    mm_error_set(error, status ? (int)status : 2, message); free(buffer.data); return NULL;
  }
  if (length_out) *length_out = buffer.size;
  return buffer.data;
}
char *mm_http_request(const mm_connection *connection, const char *path,
  const char *body, mm_error *error)
{
  return request_bytes(connection, path, body, NULL, error);
}
char *mm_http_bytes(const mm_connection *connection, const char *path,
  size_t *length, mm_error *error)
{
  *length = 0;
  return request_bytes(connection, path, NULL, length, error);
}
char *mm_http_get(const mm_connection *connection, const char *path,
                  mm_error *error)
{
  return mm_http_request(connection, path, NULL, error);
}
