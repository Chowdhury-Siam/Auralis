//! Local video tuning shared by the native hosts. Network and transport
//! settings still belong to Auralis, including for a restored Flutter setup.
use super::{Error, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;

pub(super) const SLOTS: [&str; 3] = ["customOne", "customTwo", "customThree"];

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub struct VideoTools {
    pub mpv_config: String,
    pub input_config: String,
    pub commands: BTreeMap<String, Button>,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Button {
    pub label: String,
    pub args: Vec<String>,
}

pub(crate) fn option(key: &str) -> bool {
    matches!(
        key,
        "brightness"
            | "contrast"
            | "saturation"
            | "gamma"
            | "hue"
            | "deband"
            | "deband-iterations"
            | "deband-threshold"
            | "deband-range"
            | "deband-grain"
            | "scale"
            | "dscale"
            | "cscale"
            | "interpolation"
            | "tscale"
            | "video-zoom"
            | "video-pan-x"
            | "video-pan-y"
            | "panscan"
            | "keepaspect"
            | "sub-visibility"
            | "secondary-sub-visibility"
            | "sub-pos"
            | "sub-scale"
            | "sub-delay"
            | "secondary-sub-delay"
            | "aid"
            | "sid"
            | "secondary-sid"
            | "audio-delay"
            | "speed"
            | "audio-pitch-correction"
            | "mute"
            | "pause"
            | "tone-mapping"
            | "target-peak"
            | "hdr-compute-peak"
    )
}

pub(crate) fn command(args: &[String]) -> bool {
    if args.is_empty()
        || args.len() > 8
        || args
            .iter()
            .any(|arg| arg.len() > 512 || arg.chars().any(char::is_control))
    {
        return false;
    }
    if args.len() == 3 && args[0] == "set" && args[1] == "hwdec" {
        return matches!(args[2].as_str(), "auto-safe" | "no" | "videotoolbox");
    }
    match args[0].as_str() {
        "set" | "add" | "multiply" | "cycle" | "cycle-values" => {
            args.get(1).is_some_and(|name| option(name))
        }
        "seek" | "frame-step" | "frame-back-step" | "ab-loop" | "show-text" | "revert-seek"
        | "sub-seek" | "sub-step" => true,
        _ => false,
    }
}

fn args(line: &str) -> Option<Vec<String>> {
    if line.starts_with('[') {
        return serde_json::from_str(line).ok();
    }
    // Preserve ordinary quoted arguments and comments. JSON arrays can
    // represent more elaborate values without mpv command chaining.
    let mut words = Vec::new();
    let mut word = String::new();
    let mut quoted = false;
    let mut escaped = false;
    let mut started = false;
    for character in line.chars() {
        if escaped {
            word.push(character);
            escaped = false;
        } else if character == '\\' {
            escaped = true;
        } else if character == '"' {
            quoted = !quoted;
        } else if !quoted && character == '#' {
            break;
        } else if !quoted && character.is_whitespace() {
            if started {
                words.push(std::mem::take(&mut word));
                started = false;
            }
            continue;
        } else {
            word.push(character);
        }
        started = true;
    }
    if quoted || escaped {
        return None;
    }
    if started {
        words.push(word);
    }
    Some(words)
}

impl VideoTools {
    pub fn view(&self) -> Result<Value> {
        if self.mpv_config.len() > 32 * 1024
            || self.input_config.len() > 32 * 1024
            || self.commands.len() > SLOTS.len()
            || self.commands.iter().any(|(slot, button)| {
                !SLOTS.contains(&slot.as_str())
                    || button.label.trim().is_empty()
                    || button.label.chars().any(char::is_control)
                    || button.label.encode_utf16().count() > 48
                    || !command(&button.args)
            })
        {
            return Err(Error::InvalidInput);
        }
        let mut options = BTreeMap::new();
        for line in self
            .mpv_config
            .lines()
            .map(str::trim)
            .filter(|line| !line.is_empty() && !line.starts_with('#'))
        {
            let (key, raw) = line.split_once('=').ok_or(Error::InvalidInput)?;
            let key = key.trim();
            let values = args(raw.trim()).ok_or(Error::InvalidInput)?;
            if !option(key)
                || values.len() != 1
                || values[0].len() > 512
                || values[0].chars().any(char::is_control)
            {
                return Err(Error::InvalidInput);
            }
            options.insert(key, values.into_iter().next().ok_or(Error::InvalidInput)?);
        }
        let mut bindings = BTreeMap::new();
        for line in self
            .input_config
            .lines()
            .map(str::trim)
            .filter(|line| !line.is_empty() && !line.starts_with('#'))
        {
            let (key, raw) = line
                .split_once(char::is_whitespace)
                .ok_or(Error::InvalidInput)?;
            if key.len() > 64
                || !key
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || b"+_-".contains(&byte))
            {
                return Err(Error::InvalidInput);
            }
            let values = args(raw.trim()).ok_or(Error::InvalidInput)?;
            if !command(&values) {
                return Err(Error::InvalidInput);
            }
            bindings.insert(key, values);
        }
        if bindings.len() > 128 {
            return Err(Error::Limit);
        }
        Ok(json!({"settings":self,"options":options,"bindings":bindings}))
    }

    pub fn from_flutter(video: &Value) -> Option<Self> {
        let mut tools = Self::default();
        if let Some(value) = video["mpvConfig"].as_str() {
            let candidate = Self {
                mpv_config: value.to_owned(),
                ..Self::default()
            };
            if candidate.view().is_ok() {
                tools.mpv_config = candidate.mpv_config;
            }
        }
        if let Some(value) = video["inputConfig"].as_str() {
            let candidate = Self {
                input_config: value.to_owned(),
                ..Self::default()
            };
            if candidate.view().is_ok() {
                tools.input_config = candidate.input_config;
            }
        }
        if let Some(buttons) = video["commands"].as_object() {
            for (slot, value) in buttons {
                if SLOTS.contains(&slot.as_str())
                    && let Ok(button) = serde_json::from_value::<Button>(value.clone())
                    && button.label.encode_utf16().count() <= 48
                    && !button.label.trim().is_empty()
                    && !button.label.chars().any(char::is_control)
                    && command(&button.args)
                {
                    tools.commands.insert(slot.clone(), button);
                }
            }
        }
        (tools.view().is_ok()
            && (!tools.mpv_config.is_empty()
                || !tools.input_config.is_empty()
                || !tools.commands.is_empty()))
        .then_some(tools)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn playback_tuning_and_bindings_keep_quoted_values() {
        let view = VideoTools {
            mpv_config: "deband=yes # explanation\nbrightness=-5".into(),
            input_config: "Ctrl+s show-text \"Saved position\"\nLEFT [\"seek\",\"-10\"]".into(),
            ..VideoTools::default()
        }
        .view()
        .unwrap();
        assert_eq!(view["options"]["brightness"], "-5");
        assert_eq!(
            view["bindings"]["Ctrl+s"],
            json!(["show-text", "Saved position"])
        );
        assert_eq!(view["bindings"]["LEFT"], json!(["seek", "-10"]));
        assert!(!command(&["loadfile".into(), "/path".into()]));
    }
}
