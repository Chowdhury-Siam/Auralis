use super::{Error, Result};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{self, Read},
    path::Path,
};

const REPOSITORY: &str = "Chowdhury-Siam/Auralis";
#[derive(serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Platform {
    AndroidArm64,
    WindowsX64,
    MacosArm64,
}

fn stable(value: &str) -> Option<[u32; 3]> {
    let mut pieces = value.strip_prefix('v').unwrap_or(value).split('.');
    let mut version = [0; 3];
    for number in &mut version {
        let piece = pieces.next()?;
        if piece.is_empty()
            || (piece.len() > 1 && piece.starts_with('0'))
            || !piece.bytes().all(|byte| byte.is_ascii_digit())
        {
            return None;
        }
        *number = piece.parse().ok()?;
    }
    pieces.next().is_none().then_some(version)
}

pub fn standalone_android(installed: &str, release: Value) -> Result<Value> {
    standalone(Platform::AndroidArm64, installed, release)
}

pub fn standalone(platform: Platform, installed: &str, release: Value) -> Result<Value> {
    let current = stable(installed).ok_or(Error::InvalidInput)?;
    let unavailable = json!({"update": null});
    if release["draft"].as_bool() != Some(false) || release["prerelease"].as_bool() != Some(false) {
        return Ok(unavailable);
    }
    let tag = release["tag_name"].as_str().ok_or(Error::InvalidInput)?;
    let version = stable(tag).ok_or(Error::InvalidInput)?;
    if version <= current {
        return Ok(unavailable);
    }
    let [major, minor, patch] = version;
    let version = format!("{major}.{minor}.{patch}");
    let (suffix, maximum) = match platform {
        Platform::AndroidArm64 => ("android-arm64-v8a-release.apk", 512),
        Platform::WindowsX64 => ("windows-x64-setup.exe", 1024),
        Platform::MacosArm64 => ("macos-arm64.pkg", 1024),
    };
    let name = format!("auralis-{version}-native-{suffix}");
    let assets = release["assets"].as_array().ok_or(Error::InvalidInput)?;
    let mut matching = assets
        .iter()
        .filter(|asset| asset["name"].as_str() == Some(&name));
    let Some(asset) = matching.next() else {
        return Ok(unavailable);
    };
    let url = format!("https://github.com/{REPOSITORY}/releases/download/{tag}/{name}");
    let size = asset["size"]
        .as_u64()
        .filter(|size| (1..=maximum * 1024 * 1024).contains(size))
        .ok_or(Error::InvalidInput)?;
    let digest = asset["digest"]
        .as_str()
        .and_then(|value| value.strip_prefix("sha256:"))
        .filter(|value| value.len() == 64 && value.bytes().all(|byte| byte.is_ascii_hexdigit()))
        .ok_or(Error::InvalidInput)?;
    if matching.next().is_some() || asset["browser_download_url"].as_str() != Some(&url) {
        return Err(Error::InvalidInput);
    }
    Ok(
        json!({"update": {"version": version, "url": url, "size": size, "sha256": digest.to_ascii_lowercase()}}),
    )
}

pub fn verify_artifact(path: &Path, size: u64, sha256: &str) -> Result<Value> {
    if !path.is_absolute()
        || !(1..=1024 * 1024 * 1024).contains(&size)
        || sha256.len() != 64
        || !sha256.bytes().all(|byte| byte.is_ascii_hexdigit())
    {
        return Err(Error::InvalidInput);
    }
    if !std::fs::symlink_metadata(path)
        .map_err(|_| Error::Storage)?
        .is_file()
    {
        return Err(Error::InvalidInput);
    }
    let file = File::open(path).map_err(|_| Error::Storage)?;
    let metadata = file.metadata().map_err(|_| Error::Storage)?;
    if !metadata.is_file() || metadata.len() != size {
        return Err(Error::InvalidInput);
    }
    let mut input = file.take(size + 1);
    let mut digest = Sha256::new();
    let read = io::copy(&mut input, &mut digest).map_err(|_| Error::Storage)?;
    if read != size || !format!("{:x}", digest.finalize()).eq_ignore_ascii_case(sha256) {
        return Err(Error::InvalidInput);
    }
    Ok(json!({"verified":true}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installer_verification_rejects_incomplete_and_changed_content() {
        let file = std::env::temp_dir().join(format!("auralis-update-hash-{}", std::process::id()));
        let digest = format!("{:x}", Sha256::digest(b"installer"));
        std::fs::write(&file, b"installer").unwrap();
        assert_eq!(
            verify_artifact(&file, 9, &digest).unwrap()["verified"],
            true
        );
        assert!(verify_artifact(&file, 8, &digest).is_err());
        std::fs::write(&file, b"Installer").unwrap();
        assert!(verify_artifact(&file, 9, &digest).is_err());
        std::fs::remove_file(file).unwrap();
    }

    #[test]
    fn native_desktop_updates_require_their_own_installers() {
        let mut release = json!({"draft":false,"prerelease":false,"tag_name":"v0.1.501","assets":[
            {"name":"auralis-0.1.501-windows-x64-setup.exe"},
            {"name":"auralis-0.1.501-macos-arm64.pkg"}
        ]});
        assert!(
            standalone(Platform::WindowsX64, "0.1.500", release.clone()).unwrap()["update"]
                .is_null()
        );
        assert!(
            standalone(Platform::MacosArm64, "0.1.500", release.clone()).unwrap()["update"]
                .is_null()
        );
        let name = "auralis-0.1.501-native-macos-arm64.pkg";
        release["assets"].as_array_mut().unwrap().push(json!({"name":name, "size":512,
            "digest":format!("sha256:{}", "1".repeat(64)),
            "browser_download_url":format!("https://github.com/{REPOSITORY}/releases/download/v0.1.501/{name}")}));
        assert_eq!(
            standalone(Platform::MacosArm64, "0.1.500", release.clone()).unwrap()["update"]["size"],
            512
        );
        assert!(standalone(Platform::WindowsX64, "0.1.500", release).unwrap()["update"].is_null());
    }

    #[test]
    fn native_update_requires_exact_asset_url_digest_and_newer_version() {
        let mut release =
            json!({"draft":false, "prerelease":false, "tag_name":"v0.1.500", "assets":[]});
        let name = "auralis-0.1.500-native-android-arm64-v8a-release.apk";
        let url = format!("https://github.com/{REPOSITORY}/releases/download/v0.1.500/{name}");
        release["assets"] = json!([
            {"name":"auralis-0.1.500-android-arm64-v8a-release.apk"},
            {"name":name, "size":65536, "digest":format!("sha256:{}", "A".repeat(64)), "browser_download_url":url}
        ]);
        let update = standalone_android("0.1.499", release.clone()).unwrap();
        assert_eq!(update["update"]["sha256"], "a".repeat(64));
        assert!(standalone_android("0.1.501", release.clone()).unwrap()["update"].is_null());
        release["assets"][1]["browser_download_url"] = json!("https://example.com/auralis.apk");
        assert!(standalone_android("0.1.499", release.clone()).is_err());
        release["assets"].as_array_mut().unwrap().pop();
        assert!(standalone_android("0.1.499", release).unwrap()["update"].is_null());
    }
}
