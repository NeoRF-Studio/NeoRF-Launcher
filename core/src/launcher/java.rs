use std::fs::File;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use flate2::read::GzDecoder;
use zip::ZipArchive;

use super::NeoRFError;
use crate::foundation::cancel::NeoRFCancelToken;
use crate::foundation::events::{NeoRFEvent, NeoRFEventHandler};
use crate::foundation::os::{NeoRFArch, NeoRFPlatform};
use crate::network::{NeoRFDownloadItem, NeoRFDownloader, NeoRFHttpClient};
use crate::providers::azul::{self, NeoRFAzulMeta, NeoRFPackage, NeoRFPackageQuery};
use crate::resolver::NeoRFAzulRequest;

const NEORF_ARCHIVE_TYPES: [&str; 2] = ["zip", "tar.gz"];

pub struct NeoRFAzulInstall<'a> {
    pub http: &'a NeoRFHttpClient,
    pub root: &'a Path,
    pub platform: NeoRFPlatform,
    pub arch: NeoRFArch,
    pub cancel: NeoRFCancelToken,
    pub downloads: NeoRFDownloader,
}

pub async fn neorf_install_azul(
    install: &NeoRFAzulInstall<'_>,
    request: &NeoRFAzulRequest,
    events: &NeoRFEventHandler,
) -> Result<PathBuf, NeoRFError> {
    if install.cancel.is_cancelled() {
        return Err(NeoRFError::Cancelled);
    }
    let meta = NeoRFAzulMeta::new(install.http.clone());
    let mut query = NeoRFPackageQuery {
        java_version: request.major_version.clone(),
        os: azul::neorf_platform_name(install.platform).to_owned(),
        arch: azul::neorf_arch_name(install.arch).to_owned(),
        archive_type: NEORF_ARCHIVE_TYPES[0].to_owned(),
        java_package_type: request.package_type.clone(),
    };
    let mut package: Option<NeoRFPackage> = None;
    for archive_type in NEORF_ARCHIVE_TYPES {
        query.archive_type = archive_type.to_owned();
        if let Some(found) = meta.packages(&query).await?.into_iter().next() {
            package = Some(found);
            break;
        }
    }
    let Some(package) = package else {
        return Err(NeoRFError::JavaUnavailable(
            "No Java versions found for the specified parameters.".to_owned(),
        ));
    };

    let folder = install
        .root
        .join("runtime")
        .join(format!("jre-{}", request.major_version));
    let archive_path = folder.join(&package.name);
    let extracted = folder.join(neorf_package_directory(&package.name));
    let details = meta.package_details(&package.package_uuid).await?;
    if !url::Url::parse(&details.download_url)
        .map(|url| url.scheme() == "https")
        .unwrap_or(false)
    {
        return Err(NeoRFError::Integrity(
            "Azul 运行时下载地址必须使用 HTTPS".to_owned(),
        ));
    }
    let expected_sha256 = details.sha256_hash.trim().to_ascii_lowercase();
    if expected_sha256.len() != 64 || !expected_sha256.bytes().all(|byte| byte.is_ascii_hexdigit())
    {
        return Err(NeoRFError::Integrity(
            "Azul 运行时元数据缺少有效 SHA-256".to_owned(),
        ));
    }
    let stamp = folder.join(".neorf-sha256");
    let stamp_matches = std::fs::read_to_string(&stamp)
        .map(|value| value.trim().eq_ignore_ascii_case(&expected_sha256))
        .unwrap_or(false);
    if stamp_matches && let Some(java) = neorf_locate_java(&extracted, install.platform) {
        return Ok(java);
    }

    let archive_valid = tokio::fs::metadata(&archive_path)
        .await
        .is_ok_and(|metadata| metadata.len() == details.size)
        && crate::foundation::hash::neorf_sha256_file(&archive_path)
            .map(|value| value.eq_ignore_ascii_case(&expected_sha256))
            .unwrap_or(false);
    if !archive_valid {
        let _ = tokio::fs::remove_file(&archive_path).await;
        let events = events.clone();
        let label = package.name.clone();
        install
            .downloads
            .clone()
            .download_all(
                vec![NeoRFDownloadItem {
                    url: details.download_url.clone(),
                    path: archive_path.clone(),
                    sha1: None,
                    size: Some(details.size),
                    executable: false,
                    label: label.clone(),
                    alternates: Vec::new(),
                }],
                Arc::new(move |progress| {
                    events(NeoRFEvent::Progress {
                        downloaded: progress.downloaded,
                        total: progress.total,
                        element: label.clone(),
                    });
                }),
            )
            .await?;
        let actual = crate::foundation::hash::neorf_sha256_file(&archive_path)
            .map_err(|source| neorf_io_error(&archive_path, source))?;
        if !actual.eq_ignore_ascii_case(&expected_sha256) {
            let _ = tokio::fs::remove_file(&archive_path).await;
            return Err(NeoRFError::Integrity(
                "Azul Java 运行时未通过 SHA-256 校验".to_owned(),
            ));
        }
    }

    if install.cancel.is_cancelled() {
        return Err(NeoRFError::Cancelled);
    }
    events(NeoRFEvent::Extract(format!(
        "Extracting {}...",
        package.name
    )));
    if extracted.exists() {
        tokio::fs::remove_dir_all(&extracted)
            .await
            .map_err(|source| neorf_io_error(&extracted, source))?;
    }
    let archive_for_task = archive_path.clone();
    let folder_for_task = folder.clone();
    let cancel = install.cancel.clone();
    tokio::task::spawn_blocking(move || {
        neorf_extract_archive(&archive_for_task, &folder_for_task, &cancel)
    })
    .await??;
    std::fs::write(&stamp, &expected_sha256).map_err(|source| neorf_io_error(&stamp, source))?;

    neorf_locate_java(&extracted, install.platform).ok_or_else(|| {
        NeoRFError::JavaUnavailable(format!(
            "java executable not found in {}",
            extracted.display()
        ))
    })
}

pub fn neorf_package_directory(name: &str) -> String {
    for suffix in [".tar.gz", ".zip"] {
        if let Some(stripped) = name.strip_suffix(suffix) {
            return stripped.to_owned();
        }
    }
    name.to_owned()
}

pub fn neorf_locate_java(directory: &Path, platform: NeoRFPlatform) -> Option<PathBuf> {
    let executable = match platform {
        NeoRFPlatform::Windows => "java.exe",
        _ => "java",
    };
    let direct = directory.join("bin").join(executable);
    if direct.is_file() {
        return Some(direct);
    }
    let bundle = directory
        .join("Contents")
        .join("Home")
        .join("bin")
        .join(executable);
    if bundle.is_file() {
        return Some(bundle);
    }
    let link_file = directory.join("bin");
    if link_file.is_file()
        && let Ok(target) = std::fs::read_to_string(&link_file)
    {
        let candidate = directory.join(target.trim()).join(executable);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    let mut found: Vec<PathBuf> = Vec::new();
    neorf_walk(directory, 0, &mut |path| {
        if path.file_name().and_then(|n| n.to_str()) == Some(executable)
            && path
                .parent()
                .and_then(|p| p.file_name())
                .and_then(|n| n.to_str())
                == Some("bin")
            && path.is_file()
        {
            found.push(path.to_path_buf());
        }
    });
    found.sort_by_key(|path| path.components().count());
    found.into_iter().next()
}

fn neorf_walk(directory: &Path, depth: usize, visit: &mut dyn FnMut(&Path)) {
    if depth > 5 {
        return;
    }
    let Ok(entries) = std::fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            neorf_walk(&path, depth + 1, visit);
        } else {
            visit(&path);
        }
    }
}

fn neorf_extract_archive(
    archive: &Path,
    target: &Path,
    cancel: &NeoRFCancelToken,
) -> Result<(), NeoRFError> {
    if cancel.is_cancelled() {
        return Err(NeoRFError::Cancelled);
    }
    std::fs::create_dir_all(target).map_err(|source| neorf_io_error(target, source))?;
    let name = archive
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default();
    if name.ends_with(".tar.gz") || name.ends_with(".tgz") {
        neorf_extract_tar_gz(archive, target, cancel)
    } else {
        neorf_extract_zip(archive, target, cancel)
    }
}

fn neorf_extract_tar_gz(
    archive: &Path,
    target: &Path,
    cancel: &NeoRFCancelToken,
) -> Result<(), NeoRFError> {
    let file = File::open(archive).map_err(|source| neorf_io_error(archive, source))?;
    let mut tar = tar::Archive::new(GzDecoder::new(file));
    tar.set_preserve_permissions(true);
    tar.set_overwrite(true);
    // A tar.gz is extracted one entry at a time so cancellation can stop
    // between entries instead of waiting for the whole runtime.
    for entry in tar
        .entries()
        .map_err(|source| neorf_io_error(archive, source))?
    {
        if cancel.is_cancelled() {
            return Err(NeoRFError::Cancelled);
        }
        let mut entry = entry.map_err(|source| neorf_io_error(archive, source))?;
        entry
            .unpack_in(target)
            .map_err(|source| neorf_io_error(archive, source))?;
    }
    Ok(())
}

fn neorf_extract_zip(
    archive_path: &Path,
    target: &Path,
    cancel: &NeoRFCancelToken,
) -> Result<(), NeoRFError> {
    let file = File::open(archive_path).map_err(|source| neorf_io_error(archive_path, source))?;
    let mut archive = ZipArchive::new(file).map_err(|source| NeoRFError::Zip {
        path: archive_path.display().to_string(),
        source,
    })?;
    for index in 0..archive.len() {
        if cancel.is_cancelled() {
            return Err(NeoRFError::Cancelled);
        }
        let mut entry = archive.by_index(index).map_err(|source| NeoRFError::Zip {
            path: archive_path.display().to_string(),
            source,
        })?;
        let Some(relative) = entry.enclosed_name() else {
            continue;
        };
        if relative.starts_with("META-INF") {
            continue;
        }
        let destination = target.join(&relative);
        if entry.is_dir() {
            std::fs::create_dir_all(&destination)
                .map_err(|source| neorf_io_error(&destination, source))?;
            continue;
        }
        if entry.is_symlink() {
            #[cfg(unix)]
            {
                let mut link = Vec::new();
                entry
                    .by_ref()
                    .take(4097)
                    .read_to_end(&mut link)
                    .map_err(|source| neorf_io_error(&destination, source))?;
                if link.len() > 4096 {
                    return Err(NeoRFError::Integrity(format!(
                        "Java archive symbolic link target is too long: {relative:?}"
                    )));
                }
                let link = String::from_utf8(link).map_err(|_| {
                    NeoRFError::Integrity(format!(
                        "Java archive contains an invalid symbolic link: {relative:?}"
                    ))
                })?;
                neorf_validate_symlink_target(&relative, &link)?;
                if let Some(parent) = destination.parent() {
                    std::fs::create_dir_all(parent)
                        .map_err(|source| neorf_io_error(parent, source))?;
                }
                if std::fs::symlink_metadata(&destination).is_ok() {
                    std::fs::remove_file(&destination)
                        .map_err(|source| neorf_io_error(&destination, source))?;
                }
                std::os::unix::fs::symlink(&link, &destination)
                    .map_err(|source| neorf_io_error(&destination, source))?;
                continue;
            }
            #[cfg(not(unix))]
            {
                let _ = &destination;
                return Err(NeoRFError::Integrity(format!(
                    "Java archive contains a symbolic link: {relative:?}"
                )));
            }
        }
        if let Some(parent) = destination.parent() {
            std::fs::create_dir_all(parent).map_err(|source| neorf_io_error(parent, source))?;
        }
        let mut output =
            File::create(&destination).map_err(|source| neorf_io_error(&destination, source))?;
        let mut buffer = [0u8; 64 * 1024];
        loop {
            if cancel.is_cancelled() {
                drop(output);
                let _ = std::fs::remove_file(&destination);
                return Err(NeoRFError::Cancelled);
            }
            let read = entry
                .read(&mut buffer)
                .map_err(|source| neorf_io_error(&destination, source))?;
            if read == 0 {
                break;
            }
            output
                .write_all(&buffer[..read])
                .map_err(|source| neorf_io_error(&destination, source))?;
        }
        drop(output);
        neorf_set_mode(&destination, entry.unix_mode())?;
    }
    Ok(())
}

#[cfg(unix)]
fn neorf_validate_symlink_target(relative: &Path, target: &str) -> Result<(), NeoRFError> {
    use std::path::Component;
    if target.is_empty() || Path::new(target).is_absolute() {
        return Err(NeoRFError::Integrity(format!(
            "Java archive symbolic link target is invalid: {relative:?}"
        )));
    }
    let mut depth = relative
        .parent()
        .map(|parent| {
            parent
                .components()
                .filter(|component| matches!(component, Component::Normal(_)))
                .count()
        })
        .unwrap_or(0);
    for component in Path::new(target).components() {
        match component {
            Component::Normal(_) => depth += 1,
            Component::CurDir => {}
            Component::ParentDir => {
                if depth == 0 {
                    return Err(NeoRFError::Integrity(format!(
                        "Java archive symbolic link escapes target: {relative:?}"
                    )));
                }
                depth -= 1;
            }
            Component::RootDir | Component::Prefix(_) => {
                return Err(NeoRFError::Integrity(format!(
                    "Java archive symbolic link target is invalid: {relative:?}"
                )));
            }
        }
    }
    Ok(())
}

#[cfg(unix)]
fn neorf_set_mode(path: &Path, mode: Option<u32>) -> Result<(), NeoRFError> {
    use std::os::unix::fs::PermissionsExt;
    let mode = mode
        .map(|m| m & 0o7777)
        .filter(|m| *m != 0)
        .unwrap_or(0o755);
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode))
        .map_err(|source| neorf_io_error(path, source))
}

#[cfg(not(unix))]
fn neorf_set_mode(_path: &Path, _mode: Option<u32>) -> Result<(), NeoRFError> {
    Ok(())
}

fn neorf_io_error(path: &Path, source: io::Error) -> NeoRFError {
    NeoRFError::Io {
        path: path.display().to_string(),
        source,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("neorf-core-java-{name}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn strips_archive_extensions() {
        assert_eq!(
            neorf_package_directory("zulu17.68.203-ca-jre17.0.20.1-macosx_aarch64.zip"),
            "zulu17.68.203-ca-jre17.0.20.1-macosx_aarch64"
        );
        assert_eq!(
            neorf_package_directory("zulu21.52.203-ca-jre21.0.12.1-linux_aarch64.tar.gz"),
            "zulu21.52.203-ca-jre21.0.12.1-linux_aarch64"
        );
    }

    #[test]
    fn locates_plain_bin_layout() {
        let dir = temp("plain");
        std::fs::create_dir_all(dir.join("bin")).unwrap();
        std::fs::write(dir.join("bin").join("java"), b"").unwrap();
        assert_eq!(
            neorf_locate_java(&dir, NeoRFPlatform::Linux),
            Some(dir.join("bin").join("java"))
        );
        assert_eq!(neorf_locate_java(&dir, NeoRFPlatform::Windows), None);
    }

    #[test]
    fn locates_macos_bundle_layout() {
        let dir = temp("bundle");
        let bin = dir.join("Contents").join("Home").join("bin");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::write(bin.join("java"), b"").unwrap();
        assert_eq!(
            neorf_locate_java(&dir, NeoRFPlatform::MacOs),
            Some(bin.join("java"))
        );
    }

    #[test]
    fn locates_through_node_style_link_file() {
        let dir = temp("linkfile");
        let bin = dir
            .join("zulu-8.jre")
            .join("Contents")
            .join("Home")
            .join("bin");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::write(bin.join("java"), b"").unwrap();
        std::fs::write(dir.join("bin"), "zulu-8.jre/Contents/Home/bin").unwrap();
        assert_eq!(
            neorf_locate_java(&dir, NeoRFPlatform::MacOs),
            Some(bin.join("java"))
        );
    }

    #[test]
    fn locates_nested_layout_by_walking() {
        let dir = temp("nested");
        let bin = dir.join("jdk").join("bin");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::write(bin.join("java"), b"").unwrap();
        assert_eq!(
            neorf_locate_java(&dir, NeoRFPlatform::Linux),
            Some(bin.join("java"))
        );
        assert_eq!(
            neorf_locate_java(&temp("empty"), NeoRFPlatform::Linux),
            None
        );
    }

    #[test]
    fn extracts_zip_with_directories_files_and_symlinks() {
        use std::io::Write;
        use zip::write::SimpleFileOptions;

        let dir = temp("zip");
        let archive_path = dir.join("runtime.zip");
        let mut writer = zip::ZipWriter::new(File::create(&archive_path).unwrap());
        let options = SimpleFileOptions::default().unix_permissions(0o755);
        writer.add_directory("jre/bin/", options).unwrap();
        writer.start_file("jre/bin/java", options).unwrap();
        writer.write_all(b"#!/bin/sh\n").unwrap();
        writer.start_file("META-INF/MANIFEST.MF", options).unwrap();
        writer.write_all(b"ignored").unwrap();
        #[cfg(unix)]
        writer
            .add_symlink("jre/bin/java-link", "java", options)
            .unwrap();
        writer.finish().unwrap();

        let target = dir.join("out");
        neorf_extract_archive(&archive_path, &target, &NeoRFCancelToken::new()).unwrap();
        let java = target.join("jre").join("bin").join("java");
        assert!(java.is_file());
        assert!(!target.join("META-INF").exists());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_ne!(
                std::fs::metadata(&java).unwrap().permissions().mode() & 0o111,
                0
            );
            let link = target.join("jre").join("bin").join("java-link");
            assert!(
                std::fs::symlink_metadata(&link)
                    .unwrap()
                    .file_type()
                    .is_symlink()
            );
        }
        assert_eq!(
            neorf_locate_java(&target.join("jre"), NeoRFPlatform::Linux),
            Some(java)
        );
    }
}
