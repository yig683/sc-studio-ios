#ifndef SCSTUDIO_BRIDGE_H
#define SCSTUDIO_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    void (*on_ui_event)(const char *json);
    void (*on_open_folder)(const char *path);
    void (*on_share_file)(const char *path);
    void (*on_open_external_url)(const char *url);
    void (*on_track_saved)(const char *path, const char *title, const char *artist);
    int32_t (*on_decode_to_wav)(const char *input_path, const char *wav_path, double max_secs);
} IosCallbacks;

void scs_ios_set_callbacks(IosCallbacks cbs);
int32_t scs_ios_start_server(const char *data_dir, const char *music_dir, const char *downloads_dir);
void scs_ios_free_string(char *ptr);
char *scs_ios_get_sc_bridge_js(void);
void scs_ios_handle_sc_ipc(const char *page, const char *body);
void scs_ios_update_browser_state(bool open, const char *url);
void scs_ios_cancel_pending_login(void);
void scs_ios_save_account_cookies(
    const char *user_id,
    const char *username,
    const char *avatar_url,
    const char *permalink_url,
    const char *cookies_json
);
char *scs_ios_load_account_session(const char *user_id);
char *scs_ios_load_current_account_session(void);
bool scs_ios_apply_account_auth(const char *user_id);
void scs_ios_clear_auth(void);
bool scs_ios_is_downloading(void);
char *scs_ios_get_current_identity(void);
void scs_ios_check_oauth_cookie(const char *token);
int32_t scs_ios_validate_oauth_token(const char *token);

#endif
