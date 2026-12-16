//! Audio settings are translated to libmpv filters once for all native hosts.
use super::{Error, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

const BAND_HZ: [u16; 5] = [60, 250, 1000, 4000, 12_000];

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct Profile {
    pub gains_db: [i8; 5],
    pub preamp_db: i8,
    pub normalize: Normalization,
    pub limit_peaks: bool,
}

#[derive(Clone, Copy, Default, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Normalization {
    #[default]
    Off,
    Track,
    Album,
}

impl Profile {
    pub fn options(&self) -> Result<Value> {
        if self.gains_db.iter().any(|gain| !(-12..=12).contains(gain))
            || !(-18..=6).contains(&self.preamp_db)
        {
            return Err(Error::InvalidInput);
        }
        let mut filters = Vec::new();
        if self.preamp_db != 0 {
            filters.push(format!("volume={}dB", self.preamp_db));
        }
        for (frequency, gain) in BAND_HZ.into_iter().zip(self.gains_db) {
            if gain != 0 {
                filters.push(format!(
                    "equalizer=f={frequency}:width_type=o:width=1:g={gain}"
                ));
            }
        }
        if self.limit_peaks {
            filters.push("alimiter=limit=0.95:level=0:latency=1".into());
        }
        let enabled = !filters.is_empty() || !matches!(self.normalize, Normalization::Off);
        let filters = if filters.is_empty() {
            String::new()
        } else {
            format!("@auralis:lavfi=[{}]", filters.join(","))
        };
        let replaygain = match self.normalize {
            Normalization::Off => "no",
            Normalization::Track => "track",
            Normalization::Album => "album",
        };
        Ok(
            json!({"profile": self, "filters": filters, "replaygain": replaygain,
            "bands_hz": BAND_HZ, "enabled": enabled}),
        )
    }
}
