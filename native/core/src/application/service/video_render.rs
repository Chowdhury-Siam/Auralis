//! Renderer settings shared by the native players.
use serde_json::{Value, json};

pub(crate) fn hdr(profile: &str) -> Option<Value> {
    let shaders: &[&str] = match profile {
        "off" => return Some(json!({"options":{}, "shaders":[]})),
        "pq" => &[
            "utils/clip_both.glsl",
            "transfer-function/pq_inv.glsl",
            "tone-mapping/astra.glsl",
            "gamut-mapping/bottosson.glsl",
            "transfer-function/bt1886.glsl",
        ],
        "hlg" => &[
            "utils/clip_both.glsl",
            "transfer-function/hlg_inv.glsl",
            "tone-mapping/astra.glsl",
            "gamut-mapping/bottosson.glsl",
            "transfer-function/bt1886.glsl",
        ],
        "gamut" => &[
            "transfer-function/bt1886_inv.glsl",
            "gamut-mapping/bottosson.glsl",
            "transfer-function/bt1886.glsl",
        ],
        "linear" => &[],
        _ => return None,
    };
    let linear = profile == "linear";
    let transfer = match profile {
        "gamut" => "bt.1886",
        "linear" => "auto",
        other => other,
    };
    Some(json!({"shaders":shaders,"options":{
        "target-colorspace-hint":if linear {"yes"} else {"no"},
        "target-colorspace-hint-mode":"target",
        "target-prim":if linear {"auto"} else {"bt.2020"},
        "target-trc":transfer,
        "target-peak":"auto",
        "inverse-tone-mapping":if linear {"yes"} else {"no"},
        "tone-mapping":if linear {"clip"} else {"auto"},
        "hdr-compute-peak":if linear {"yes"} else {"no"},
        "hdr-reference-white":"203",
        "tone-mapping-visualize":"no",
        "glsl-shader-opts":if profile == "pq" {"auto_exposure_limit_positive=1.02"} else {""},
    }}))
}

// The foreground keeps its source resolution. Blur is applied to a small copy
// before stretching it into the bars. Skip HDR and large rasters at the hosts.
pub(crate) fn ambient(mode: &str, width: u32, height: u32, aspect: f64) -> Option<String> {
    let blur = match mode {
        "glow" => 8,
        "frame" => 3,
        _ => return None,
    };
    if !(16..=3840).contains(&width)
        || !(16..=2160).contains(&height)
        || !(0.45..=3.3).contains(&aspect)
    {
        return None;
    }
    let aligned = |value: f64| value.ceil() as u32 & !1;
    let wide = aligned(f64::from(height) * aspect).max(width);
    let high = aligned(f64::from(width) / aspect).max(height);
    if wide > 3840 || high > 2160 || (wide - width < 8 && high - height < 8) {
        return None;
    }
    let gain = if mode == "glow" { "0.55" } else { "0.85" };
    Some(format!(
        "@auralis-ambient:lavfi=[split=2[fg][bg];[bg]scale=96:64,boxblur={blur}:1,scale={wide}:{high},eq=brightness=-0.08:saturation={gain}[bars];[bars][fg]overlay=(W-w)/2:(H-h)/2:shortest=1]"
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ambient_bounds_and_hdr_assets() {
        assert!(
            ambient("glow", 1280, 720, 1.0)
                .unwrap()
                .contains("scale=1280:1280")
        );
        assert!(ambient("off", 1280, 720, 1.0).is_none());
        assert!(ambient("frame", 3840, 2160, 1.0).is_none());
        assert_eq!(
            hdr("pq").unwrap()["shaders"][1],
            "transfer-function/pq_inv.glsl"
        );
    }
}
