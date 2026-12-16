//! Per-client authorization decisions driven by accepted TDLib events.
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Eq)]
#[repr(i32)]
enum State {
    #[serde(rename = "authorizationStateWaitTdlibParameters")]
    Parameters = 1,
    #[serde(rename = "authorizationStateWaitPhoneNumber")]
    Phone,
    #[serde(rename = "authorizationStateWaitCode")]
    Code,
    #[serde(rename = "authorizationStateWaitPassword")]
    Password,
    #[serde(rename = "authorizationStateWaitEmailAddress")]
    Email,
    #[serde(rename = "authorizationStateWaitEmailCode")]
    EmailCode,
    #[serde(rename = "authorizationStateWaitOtherDeviceConfirmation")]
    Qr,
    #[serde(rename = "authorizationStateReady")]
    Ready,
    #[serde(rename = "authorizationStateLoggingOut")]
    LoggingOut,
    #[serde(rename = "authorizationStateClosing")]
    Closing,
    #[serde(rename = "authorizationStateClosed")]
    Closed,
    #[default]
    #[serde(other)]
    Unknown = 0,
}

#[derive(Deserialize)]
struct Observed<'a> {
    #[serde(rename = "@type")]
    kind: &'a str,
    authorization_state: Option<ObservedState>,
}

#[derive(Deserialize)]
struct ObservedState {
    #[serde(rename = "@type")]
    state: State,
}

#[path = "telegram_vault.rs"]
pub(crate) mod vault;

#[derive(Deserialize)]
struct VaultTarget {
    account: String,
    database_directory: String,
    files_directory: String,
    device_model: String,
    system_version: String,
    application_version: String,
}

impl VaultTarget {
    fn valid(&self) -> bool {
        self.account.len() == 64 && self.account.bytes().all(|byte| byte.is_ascii_hexdigit())
    }

    fn configuration(self, credentials: vault::Credentials) -> Configuration {
        Configuration {
            database_directory: self.database_directory,
            files_directory: self.files_directory,
            database_encryption_key: credentials.database_key,
            api_id: credentials.api_id,
            api_hash: credentials.api_hash,
            device_model: self.device_model,
            system_version: self.system_version,
            application_version: self.application_version,
        }
    }
}

#[derive(Deserialize)]
struct Configuration {
    database_directory: String,
    files_directory: String,
    database_encryption_key: String,
    api_id: u32,
    api_hash: String,
    device_model: String,
    system_version: String,
    application_version: String,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Action {
    Status,
    Configure {
        configuration: Configuration,
    },
    Restore {
        configuration: Configuration,
    },
    RestoreWindowsVault {
        vault: WindowsVault,
    },
    RestorePlatformVault {
        vault: VaultTarget,
        credentials: String,
        proxy_credentials: Option<String>,
    },
    Submit {
        value: String,
    },
    ChangePhone {
        value: String,
    },
    RequestQr,
    CancelQr,
    SignOut,
}

#[derive(Deserialize)]
struct WindowsVault {
    path: std::path::PathBuf,
    proxy_path: Option<std::path::PathBuf>,
    #[serde(flatten)]
    target: VaultTarget,
}

#[derive(Deserialize)]
#[serde(tag = "mode", rename_all = "snake_case", deny_unknown_fields)]
enum StartupProxy {
    Direct,
    Mtproto {
        server: String,
        port: u16,
        secret: String,
    },
}

impl StartupProxy {
    fn saved(bytes: &[u8]) -> Option<Self> {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum Saved {
            Mtproto {
                server: String,
                port: u16,
                secret: String,
            },
            Direct(Empty),
        }

        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Empty {}

        if bytes.len() > 64 * 1024 {
            return None;
        }
        match serde_json::from_slice(bytes).ok()? {
            Saved::Direct(_) => Some(Self::Direct),
            Saved::Mtproto {
                server,
                port,
                secret,
            } => Some(Self::Mtproto {
                server,
                port,
                secret,
            }),
        }
    }

    fn validated(self) -> Option<Self> {
        self.to_request().ok()?;
        Some(self)
    }

    fn to_request(&self) -> Result<(Value, &'static str), i32> {
        let Self::Mtproto {
            server,
            port,
            secret,
        } = self
        else {
            return Ok((json!({"@type":"disableProxy"}), "ok"));
        };
        let valid_host = server.parse::<std::net::IpAddr>().is_ok()
            || (server.len() <= 253
                && server.split('.').all(|part| {
                    !part.is_empty()
                        && part.len() <= 63
                        && !part.starts_with('-')
                        && !part.ends_with('-')
                        && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
                }));
        let valid_secret = match secret.len() {
            32 => true,
            34 => secret
                .get(..2)
                .is_some_and(|prefix| prefix.eq_ignore_ascii_case("dd")),
            length @ 36..=510 => {
                length % 2 == 0
                    && secret
                        .get(..2)
                        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("ee"))
            }
            _ => false,
        } && secret.bytes().all(|byte| byte.is_ascii_hexdigit());
        if !valid_host || *port == 0 || !valid_secret {
            return Err(INVALID_INPUT);
        }
        Ok((
            json!({"@type":"addProxy","enable":true,"comment":"Auralis","proxy":{
                "@type":"proxy","server":server,"port":port,
                "type":{"@type":"proxyTypeMtproto","secret":secret}
            }}),
            "addedProxy",
        ))
    }
}

#[derive(Deserialize)]
struct Command {
    #[serde(rename = "@extra")]
    key: String,
    startup_proxy: Option<StartupProxy>,
    #[serde(flatten)]
    action: Action,
}

impl Configuration {
    fn parameters(&self) -> Result<Value, i32> {
        if self.api_id == 0
            || self.api_hash.len() != 32
            || !self.api_hash.bytes().all(|byte| byte.is_ascii_hexdigit())
            || self.database_directory.is_empty()
            || self.files_directory.is_empty()
        {
            return Err(INVALID_INPUT);
        }
        Ok(json!({
            "@type":"setTdlibParameters", "use_test_dc":false,
            "database_directory":self.database_directory, "files_directory":self.files_directory,
            "database_encryption_key":self.database_encryption_key, "use_file_database":true,
            "use_chat_info_database":true, "use_message_database":true, "use_secret_chats":false,
            "api_id":self.api_id,"api_hash":self.api_hash,"system_language_code":"en",
            "device_model":self.device_model,"system_version":self.system_version,
            "application_version":self.application_version
        }))
    }
}

pub(crate) enum Plan {
    Request(Value),
    Restore {
        key: String,
        parameters: Value,
        status_known: bool,
        proxy: Option<(Value, &'static str)>,
        proxy_unavailable: bool,
    },
}

pub(crate) const INVALID_INPUT: i32 = -1;
pub(crate) const INVALID_STATE: i32 = -2;
pub(crate) const VAULT_UNAVAILABLE: i32 = -3;

#[derive(Default)]
pub(crate) struct Authorization {
    state: State,
    seen_update: bool,
}

impl Authorization {
    pub fn observe(&mut self, event_bytes: &[u8]) {
        if memchr::memmem::find(event_bytes, b"uthorizationState").is_none() {
            return;
        }
        let Ok(event) = serde_json::from_slice::<Observed>(event_bytes) else {
            return;
        };
        if event.kind == "updateAuthorizationState"
            && let Some(state) = event.authorization_state
        {
            self.seen_update = true;
            self.state = state.state;
        } else if !self.seen_update && event.kind.starts_with("authorizationState") {
            // Bootstrap queries can precede an update. Once updates arrive, a
            // delayed bootstrap reply must never overwrite the ordered state.
            if let Ok(snapshot) = serde_json::from_slice::<ObservedState>(event_bytes) {
                self.state = snapshot.state;
            }
        }
    }

    pub fn state(&self) -> i32 {
        self.state as i32
    }

    pub fn plan(&self, data: &[u8]) -> Result<Plan, i32> {
        let command: Command = serde_json::from_slice(data).map_err(|_| INVALID_INPUT)?;
        let mut request = match command.action {
            Action::Status => json!({"@type":"getAuthorizationState"}),
            Action::Configure { configuration } if self.state == State::Parameters => {
                configuration.parameters()?
            }
            Action::Restore { configuration }
                if matches!(self.state, State::Unknown | State::Parameters) =>
            {
                return self.restore(command.key, configuration, command.startup_proxy, false);
            }
            Action::RestoreWindowsVault {
                vault:
                    WindowsVault {
                        path,
                        proxy_path,
                        target,
                    },
            } if matches!(self.state, State::Unknown | State::Parameters) => {
                if !target.valid() {
                    return Err(INVALID_INPUT);
                }
                let credentials = vault::open(&path, &target.account).ok_or(VAULT_UNAVAILABLE)?;
                let protected_route = proxy_path.is_some() && command.startup_proxy.is_none();
                let proxy = command.startup_proxy.or_else(|| {
                    let path = proxy_path?;
                    let proxy = vault::with_dpapi(&path, StartupProxy::saved)?;
                    proxy.validated()
                });
                let unavailable = protected_route && proxy.is_none();
                return self.restore(
                    command.key,
                    target.configuration(credentials),
                    proxy,
                    unavailable,
                );
            }
            Action::RestorePlatformVault {
                vault: target,
                credentials,
                proxy_credentials,
            } if matches!(self.state, State::Unknown | State::Parameters) => {
                if !target.valid() {
                    return Err(INVALID_INPUT);
                }
                let credentials = vault::decode(credentials.as_bytes(), &target.account)
                    .ok_or(VAULT_UNAVAILABLE)?;
                let protected_route =
                    proxy_credentials.is_some() && command.startup_proxy.is_none();
                let proxy = command
                    .startup_proxy
                    .or_else(|| StartupProxy::saved(proxy_credentials?.as_bytes())?.validated());
                let unavailable = protected_route && proxy.is_none();
                return self.restore(
                    command.key,
                    target.configuration(credentials),
                    proxy,
                    unavailable,
                );
            }
            Action::Submit { value } => self.submit(&value)?,
            Action::ChangePhone { value } if self.state == State::Code => phone(&value)?,
            Action::RequestQr if matches!(self.state, State::Phone | State::Code) => {
                json!({"@type":"requestQrCodeAuthentication","other_user_ids":[]})
            }
            Action::CancelQr if self.state == State::Qr => json!({"@type":"logOut"}),
            Action::SignOut if !matches!(self.state, State::Closing | State::Closed) => {
                json!({"@type":"logOut"})
            }
            _ => return Err(INVALID_STATE),
        };
        request["@extra"] = json!(command.key);
        Ok(Plan::Request(request))
    }

    fn restore(
        &self,
        key: String,
        configuration: Configuration,
        proxy: Option<StartupProxy>,
        proxy_unavailable: bool,
    ) -> Result<Plan, i32> {
        if configuration.database_encryption_key.is_empty() {
            return Err(INVALID_INPUT);
        }
        Ok(Plan::Restore {
            key,
            parameters: configuration.parameters()?,
            status_known: self.state == State::Parameters,
            proxy: proxy.as_ref().map(StartupProxy::to_request).transpose()?,
            proxy_unavailable,
        })
    }

    #[cfg(test)]
    fn request(&self, data: &[u8]) -> Result<Value, i32> {
        match self.plan(data)? {
            Plan::Request(value) => Ok(value),
            Plan::Restore { .. } => Err(INVALID_STATE),
        }
    }

    pub fn ready(&self) -> bool {
        self.state == State::Ready
    }

    pub fn takes_parameters(&self) -> bool {
        self.state == State::Parameters
    }

    fn submit(&self, value: &str) -> Result<Value, i32> {
        if value.is_empty() {
            return Err(INVALID_INPUT);
        }
        Ok(match self.state {
            State::Phone => phone(value)?,
            State::Code => json!({"@type":"checkAuthenticationCode","code":value.trim()}),
            State::Password => json!({"@type":"checkAuthenticationPassword","password":value}),
            State::Email => {
                json!({"@type":"setAuthenticationEmailAddress","email_address":value.trim()})
            }
            State::EmailCode => json!({
                "@type":"checkAuthenticationEmailCode",
                "code":{"@type":"emailAddressAuthenticationCode","code":value.trim()}
            }),
            _ => return Err(INVALID_STATE),
        })
    }
}

fn phone(value: &str) -> Result<Value, i32> {
    let filtered: String = value
        .chars()
        .filter(|ch| !ch.is_whitespace() && !matches!(ch, '(' | ')' | '.' | '-'))
        .collect();
    let digits = filtered
        .strip_prefix('+')
        .or_else(|| filtered.strip_prefix("00"))
        .ok_or(INVALID_INPUT)?;
    if !(5..=15).contains(&digits.len())
        || digits.starts_with('0')
        || !digits.bytes().all(|digit| digit.is_ascii_digit())
    {
        return Err(INVALID_INPUT);
    }
    Ok(json!({"@type":"setAuthenticationPhoneNumber","phone_number":format!("+{digits}")}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_packaged_proxy_documents_and_preserves_invalid_vaults() {
        let direct = StartupProxy::saved(b"{}").unwrap().to_request().unwrap();
        assert_eq!(direct.0["@type"], "disableProxy");
        assert!(StartupProxy::saved(br#"{"port":443}"#).is_none());
        let saved = json!({"server":"relay.example", "port":443, "secret":"ab".repeat(16)});
        let (request, expected) = StartupProxy::saved(saved.to_string().as_bytes())
            .unwrap()
            .to_request()
            .unwrap();
        assert_eq!(request["@type"], "addProxy");
        assert_eq!(expected, "addedProxy");
        assert_eq!(request["proxy"]["server"], "relay.example");
    }

    #[test]
    fn ordered_updates_win_and_credentials_are_validated_for_each_step() {
        let mut auth = Authorization::default();
        assert_eq!(
            auth.request(br#"{"op":"status","@extra":"bootstrap"}"#)
                .unwrap(),
            json!({"@type":"getAuthorizationState","@extra":"bootstrap"})
        );
        auth.observe(br#"{"@type":"authorizationStateWaitPhoneNumber","@extra":"1"}"#);
        let number = auth
            .request(br#"{"op":"submit","value":"00 880-1200","@extra":"2"}"#)
            .unwrap();
        assert_eq!(number["phone_number"], "+8801200");
        auth.observe(br#"{"@type":"updateAuthorizationState","authorization_state":{"@type":"authorizationStateWaitPassword"}}"#);
        auth.observe(br#"{"@type":"authorizationStateWaitPhoneNumber","@extra":"3"}"#);
        let password = auth
            .request(br#"{"op":"submit","value":" secret ","@extra":"4"}"#)
            .unwrap();
        assert_eq!(password["password"], " secret ");
        assert_eq!(
            auth.request(br#"{"op":"request_qr","@extra":"5"}"#),
            Err(INVALID_STATE)
        );
    }

    #[test]
    fn qr_and_email_actions_use_typed_tdlib_methods() {
        let mut auth = Authorization::default();
        let command =
            |op: &str, value: &str| json!({"op":op, "value":value, "@extra":"1"}).to_string();
        for (state, op, value, expected) in [
            ("WaitCode", "request_qr", "", "requestQrCodeAuthentication"),
            ("WaitOtherDeviceConfirmation", "cancel_qr", "", "logOut"),
            (
                "WaitEmailAddress",
                "submit",
                " email@example.test ",
                "setAuthenticationEmailAddress",
            ),
            (
                "WaitEmailCode",
                "submit",
                " 12345 ",
                "checkAuthenticationEmailCode",
            ),
            (
                "WaitCode",
                "change_phone",
                "+4412000",
                "setAuthenticationPhoneNumber",
            ),
        ] {
            auth.observe(
                json!({"@type":"updateAuthorizationState",
                       "authorization_state":{"@type":format!("authorizationState{state}")}})
                .to_string()
                .as_bytes(),
            );
            let request = auth.request(command(op, value).as_bytes()).unwrap();
            assert_eq!(request["@type"], expected);
            if state == "WaitEmailCode" {
                assert_eq!(request["code"]["code"], "12345");
            }
        }
    }
}
