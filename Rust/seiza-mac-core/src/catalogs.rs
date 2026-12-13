//! Mac-only adapter for a focused parallax download. The upstream C preset
//! uses full catalog sets for combined installation. Downloads, cache,
//! hashing and atomic installation come from seiza-download.
use seiza::catalog::{ObjectDistances, StarDistanceCatalog};
use seiza::objects::ObjectCatalog;
use seiza_download::{
    CachePolicy, CatalogArtifact, CatalogManager, CatalogSet, Dataset, DownloadEvent,
};
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

type Progress = Option<unsafe extern "C" fn(*const c_char, *mut c_void)>;

fn selection() -> CatalogSet {
    CatalogSet::star_distances()
        .with(Dataset::ObjectDistances)
        .with(Dataset::Objects)
}

unsafe fn directory(pointer: *const c_char) -> Result<PathBuf, String> {
    if pointer.is_null() {
        return Ok(seiza::data_paths::default_catalog_dir());
    }
    let value = unsafe { CStr::from_ptr(pointer) }
        .to_str()
        .map_err(|error| error.to_string())?;
    if value.is_empty() {
        return Err("The catalogue directory must not be empty".into());
    }
    Ok(PathBuf::from(value))
}

fn status(directory: Option<&Path>) -> Value {
    let destination = directory
        .map(Path::to_path_buf)
        .unwrap_or_else(seiza::data_paths::default_catalog_dir);
    let component = |name: &str,
                     resolved: Result<Option<PathBuf>, seiza::data_paths::DataPathError>,
                     read: &dyn Fn(&Path) -> Result<Value, String>| {
        let path = match resolved {
            Ok(Some(path)) => path,
            Ok(None) => destination.join(name),
            Err(error) => {
                return json!({"available": false, "path": destination.join(name),
                    "error": error.to_string()});
            }
        };
        match read(&path) {
            Ok(mut value) => {
                value["available"] = true.into();
                value["path"] = path.to_string_lossy().as_ref().into();
                value
            }
            Err(error) => json!({"available": false, "path": path,
                "error": if path.exists() { Some(error) } else { None }}),
        }
    };
    let stars = match directory {
        Some(path) => Ok(Some(path.join("star-distances.bin"))),
        None => seiza::data_paths::star_distances(None),
    };
    let object_catalog = match directory {
        Some(path) => Ok(path.join("objects.bin")),
        None => seiza::data_paths::objects(None),
    };
    let objects = match directory {
        Some(path) => Ok(Some(path.join("object-distances.bin"))),
        None => match &object_catalog {
            Ok(path) => seiza::data_paths::object_distances_beside(None, path),
            Err(_) => seiza::data_paths::object_distances(None),
        },
    };
    json!({"directory": destination,
        "stars": component("star-distances.bin", stars, &|path| {
            StarDistanceCatalog::open(path)
                .map(|catalog| json!({"maxMagnitude": catalog.max_mag(), "starCount": catalog.star_count()}))
                .map_err(|error| error.to_string())
        }),
        "objects": component("object-distances.bin", objects, &|path| {
            let catalog = object_catalog.as_ref().map_err(|error| error.to_string())?;
            matching_object_distances(catalog, path)?;
            Ok(json!({}))
        }),
    })
}

fn progress_json(event: DownloadEvent, completed: usize) -> Value {
    let (phase, message, name, bytes) = match event {
        DownloadEvent::FetchingManifest { .. } => (
            "manifest",
            "Checking the mirror for offline distances…".into(),
            None,
            None,
        ),
        DownloadEvent::UsingCachedManifest { version, .. } => (
            "manifest",
            format!("Using catalogue manifest {version}"),
            None,
            None,
        ),
        DownloadEvent::CacheHit { name, .. } => (
            "preparing",
            format!("Using cached {name}"),
            Some(name),
            None,
        ),
        DownloadEvent::DownloadStarted { name, bytes } => (
            "downloading",
            format!("Downloading {name}"),
            Some(name),
            Some((0, bytes, 0)),
        ),
        DownloadEvent::DownloadProgress {
            name,
            downloaded,
            total,
            written,
        } => (
            "downloading",
            format!("Downloading {name}"),
            Some(name),
            Some((downloaded, total, written)),
        ),
        DownloadEvent::DownloadComplete { name, .. } => {
            ("preparing", format!("Downloaded {name}"), Some(name), None)
        }
        DownloadEvent::Verifying { name } => (
            "verifying",
            format!("Verifying SHA-256 for {name}"),
            Some(name),
            None,
        ),
        DownloadEvent::Installing { name, .. } => {
            ("installing", format!("Installing {name}"), Some(name), None)
        }
        DownloadEvent::InstallComplete { name, .. } => {
            ("installing", format!("Installed {name}"), Some(name), None)
        }
    };
    json!({"phase": phase, "message": message, "fileName": name,
        "filesCompleted": completed, "filesTotal": 3,
        "bytesCompleted": bytes.map(|b| b.0), "bytesTotal": bytes.map(|b| b.1), "writtenBytes": bytes.map(|b| b.2)})
}

fn send(callback: Progress, context: usize, value: Value) {
    if let Some(callback) = callback {
        let text = CString::new(value.to_string()).expect("JSON escapes NULs");
        unsafe { callback(text.as_ptr(), context as *mut c_void) };
    }
}

fn download_error(error: seiza_download::Error) -> String {
    if let seiza_download::Error::Manifest(message) = &error
        && let Some(missing) = message.strip_prefix("requested file(s) unavailable: ")
        && missing
            .split(';')
            .next()
            .is_some_and(|names| names.contains("star-distances.bin"))
    {
        return "The stellar distance database is not published on the Seiza mirror yet. Try Download Offline Distances again after the upload finishes.".into();
    }
    error.to_string()
}

fn matching_object_distances(objects: &Path, distances: &Path) -> Result<(), String> {
    let catalog = ObjectCatalog::open(objects).map_err(|error| {
        format!(
            "Object catalog {} could not be read: {error}",
            objects.display()
        )
    })?;
    ObjectDistances::open(distances, &catalog)
        .map(|_| ())
        .map_err(|error| error.to_string())
}

async fn install_verified_distances(
    artifacts: &[&CatalogArtifact],
    directory: &Path,
    report: impl Fn(DownloadEvent),
) -> Result<(), String> {
    use seiza_download::bundle::{Installed, hardlink_or_copy, replace_file, verify_file};

    let find = |dataset: Dataset| -> Result<&CatalogArtifact, String> {
        artifacts
            .iter()
            .copied()
            .find(|artifact| artifact.name == dataset.file_name())
            .ok_or_else(|| format!("Missing {} in the distance bundle.", dataset.file_name()))
    };
    let stars = find(Dataset::StarDistances)?;
    let objects = find(Dataset::Objects)?;
    let distances = find(Dataset::ObjectDistances)?;
    let incoming_depth = StarDistanceCatalog::open(&stars.path)
        .map_err(|error| format!("Could not read the downloaded stellar distances: {error}"))?
        .max_mag();
    let installed_stars = directory.join(&stars.name);
    let has_deeper_stars = || {
        StarDistanceCatalog::open(&installed_stars)
            .is_ok_and(|catalog| catalog.max_mag() > incoming_depth)
    };
    let mut selected = Vec::new();
    if !has_deeper_stars() {
        selected.push(stars);
    }

    let installed_objects = directory.join(&objects.name);
    // Prefer the installed object catalog when the new distances already match.
    // Otherwise validate the published pair before replacing either file.
    let object_result = if matching_object_distances(&installed_objects, &distances.path).is_ok() {
        selected.push(distances);
        Ok(())
    } else {
        matching_object_distances(&objects.path, &distances.path).map(|()| {
            selected.extend([objects, distances]);
        })
    };

    if !selected.is_empty() {
        std::fs::create_dir_all(directory).map_err(|error| error.to_string())?;
        let staging = tempfile::Builder::new()
            .prefix(".seiza-distances-")
            .tempdir_in(directory)
            .map_err(|error| error.to_string())?;
        for artifact in &selected {
            let path = staging.path().join(&artifact.name);
            report(DownloadEvent::Installing {
                name: artifact.name.clone(),
                path: directory.join(&artifact.name),
            });
            if hardlink_or_copy(&artifact.path, &path)
                .await
                .map_err(|error| error.to_string())?
                == Installed::Copied
            {
                verify_file(&path, artifact.bytes, &artifact.sha256, &artifact.name)
                    .await
                    .map_err(|error| error.to_string())?;
            }
        }
        for artifact in selected {
            let target = directory.join(&artifact.name);
            if artifact.name == stars.name && has_deeper_stars() {
                continue;
            }
            if artifact.name == distances.name {
                matching_object_distances(
                    &installed_objects,
                    &staging.path().join(&artifact.name),
                )?;
            }
            replace_file(&staging.path().join(&artifact.name), &target)
                .await
                .map_err(|error| error.to_string())?;
            report(DownloadEvent::InstallComplete {
                name: artifact.name.clone(),
                path: target,
            });
        }
    }
    object_result.map_err(|_| {
        "Stellar distances are ready. The Seiza mirror's object distances do not match its object catalog. Existing object files were kept. Try again after the mirror is updated.".into()
    })
}

fn install(directory: &Path, callback: Progress, context: usize) -> Result<(), String> {
    let manager = CatalogManager::builder()
        .policy(CachePolicy::ForceRefresh)
        .build()
        .map_err(|e| e.to_string())?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| e.to_string())?;
    runtime.block_on(async {
        let bundle = manager
            .ensure_with(&selection(), |event| {
                send(callback, context, progress_json(event, 0))
            })
            .await
            .map_err(download_error)?;
        // Explicit verification also re-hashes existing cached artifacts.
        bundle
            .verify_with(|event| send(callback, context, progress_json(event, 0)))
            .await
            .map_err(|error| error.to_string())?;
        let completed = AtomicUsize::new(0);
        install_verified_distances(
            &bundle.artifacts().collect::<Vec<_>>(),
            directory,
            |event| {
                if matches!(event, DownloadEvent::InstallComplete { .. }) {
                    completed.fetch_add(1, Ordering::Relaxed);
                }
                send(
                    callback,
                    context,
                    progress_json(event, completed.load(Ordering::Relaxed)),
                );
            },
        )
        .await
    })?;
    send(
        callback,
        context,
        json!({"phase": "complete", "message": "Offline parallax catalogues installed and verified.", "filesCompleted": 3, "filesTotal": 3}),
    );
    Ok(())
}

pub(crate) fn boundary<T>(
    error_out: *mut *mut c_char,
    operation: impl FnOnce() -> Result<T, String>,
) -> Option<T> {
    if !error_out.is_null() {
        unsafe { *error_out = std::ptr::null_mut() };
    }
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(operation))
        .unwrap_or_else(|_| Err("Catalogue operation failed unexpectedly".into()));
    match result {
        Ok(value) => Some(value),
        Err(error) => {
            if !error_out.is_null() {
                let text = CString::new(error.replace('\0', " ")).expect("NULs removed");
                unsafe { *error_out = text.into_raw() };
            }
            None
        }
    }
}

/// Validate local distance databases without scanning every record.
/// Returned JSON/error strings are released with seiza_string_free.
/// # Safety
/// Directory is null or a NUL-terminated UTF-8 path. error_out is null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seiza_mac_distance_catalog_status_json(
    directory_pointer: *const c_char,
    error_out: *mut *mut c_char,
) -> *mut c_char {
    boundary(error_out, || {
        let directory = unsafe { directory(directory_pointer) }?;
        let explicit = (!directory_pointer.is_null()).then_some(directory.as_path());
        Ok(CString::new(status(explicit).to_string())
            .expect("JSON escapes NULs")
            .into_raw())
    })
    .unwrap_or(std::ptr::null_mut())
}

/// Install only stellar distances, object distances, and the object catalogue.
/// Synchronous: run on a worker thread outside any Tokio runtime. Callback JSON
/// is borrowed for the callback duration. Failed setup is safe to retry.
/// # Safety
/// Directory is null or a NUL-terminated UTF-8 path; error_out is null or writable.
/// Callback/context must remain valid until this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seiza_mac_catalog_setup_parallax(
    directory_pointer: *const c_char,
    callback: Progress,
    context: *mut c_void,
    error_out: *mut *mut c_char,
) -> bool {
    boundary(error_out, || {
        let directory = unsafe { directory(directory_pointer) }?;
        install(&directory, callback, context as usize)
    })
    .is_some()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parallax_selection_and_compressed_progress_are_precise() {
        let hash = "a".repeat(64);
        let files: Vec<_> = seiza_download::REQUIRED_BUNDLE_FILES
            .iter()
            .copied()
            .chain([
                "star-distances.bin",
                "object-distances.bin",
                "stars-deep-gaia20.bin",
            ])
            .map(|name| {
                json!({"name": name, "bytes": 1, "sha256": hash,
                "key": format!("artifacts/{hash}/{name}")})
            })
            .collect();
        let document = json!({"version": "catalog-bundle-v4-test", "files": files});
        let manifest =
            seiza_download::BundleManifest::parse(&serde_json::to_vec(&document).unwrap()).unwrap();
        let files = manifest.plan(&selection()).unwrap();
        assert_eq!(files.len(), 3);
        let mut unpublished = manifest.clone();
        unpublished
            .files
            .retain(|file| file.name != "star-distances.bin");
        let error = unpublished.plan(&selection()).unwrap_err();
        assert!(download_error(error).contains("not published on the Seiza mirror yet"));
        let event = progress_json(
            DownloadEvent::DownloadProgress {
                name: "star-distances.bin".into(),
                downloaded: 20,
                total: 100,
                written: 60,
            },
            0,
        );
        assert_eq!(event["bytesCompleted"], 20);
        assert_eq!(event["writtenBytes"], 60);
        assert_eq!(event["filesTotal"], 3);
    }
    #[test]
    fn status_rejects_corruption_and_reads_star_depth() {
        let temp = tempfile::tempdir().unwrap();
        assert_eq!(status(Some(temp.path()))["stars"]["available"], false);
        std::fs::write(temp.path().join("star-distances.bin"), b"bad").unwrap();
        assert!(status(Some(temp.path()))["stars"]["error"].is_string());
        seiza::catalog::StarDistanceCatalogBuilder::new(16, 2016.0, 17.0, "test")
            .write_to(&temp.path().join("star-distances.bin"))
            .unwrap();
        let result = status(Some(temp.path()));
        assert_eq!(result["stars"]["available"], true);
        assert_eq!(result["stars"]["maxMagnitude"], 17.0);
        assert_eq!(result["objects"]["available"], false);
    }

    fn write_object_pair(directory: &Path) {
        let path = directory.join("objects.bin");
        ObjectCatalog::default().write_to(&path).unwrap();
        let catalog = ObjectCatalog::open(&path).unwrap();
        seiza::catalog::ObjectDistancesBuilder::new("test", catalog.fingerprint().unwrap())
            .write_to(&directory.join("object-distances.bin"))
            .unwrap();
    }

    #[test]
    fn offline_install_preserves_deeper_stars_and_requires_matching_object_files() {
        let mirror = tempfile::tempdir().unwrap();
        let installed = tempfile::tempdir().unwrap();
        let fresh = tempfile::tempdir().unwrap();
        write_object_pair(mirror.path());
        write_object_pair(installed.path());
        let write_stars = |directory: &Path, depth| {
            seiza::catalog::StarDistanceCatalogBuilder::new(16, 2016.0, depth, "test")
                .write_to(&directory.join("star-distances.bin"))
                .unwrap();
        };
        write_stars(mirror.path(), 13.0);
        write_stars(installed.path(), 17.0);
        let artifact_names = ["objects.bin", "object-distances.bin", "star-distances.bin"];
        let load = || {
            artifact_names.map(|name| {
                let path = mirror.path().join(name);
                let bytes = std::fs::read(&path).unwrap();
                CatalogArtifact {
                    name: name.into(),
                    bytes: bytes.len() as u64,
                    sha256: seiza_download::bundle::sha256_hex(&bytes),
                    path,
                }
            })
        };
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime.block_on(async {
            let valid = load();
            install_verified_distances(&valid.each_ref(), fresh.path(), |_| {})
                .await
                .unwrap();
            assert_eq!(status(Some(fresh.path()))["objects"]["available"], true);

            let before =
                artifact_names.map(|name| std::fs::read(installed.path().join(name)).unwrap());
            // Use a separate mirror directory entry so prior hard links stay immutable.
            let distances = mirror.path().join("object-distances.bin");
            std::fs::remove_file(&distances).unwrap();
            seiza::catalog::ObjectDistancesBuilder::new("other catalog", [0; 32])
                .write_to(&distances)
                .unwrap();
            let invalid = load();
            let error = install_verified_distances(&invalid.each_ref(), installed.path(), |_| {})
                .await
                .unwrap_err();
            assert!(error.contains("mirror's object distances do not match"));
            let after =
                artifact_names.map(|name| std::fs::read(installed.path().join(name)).unwrap());
            assert_eq!(before, after);
            assert_eq!(
                status(Some(installed.path()))["stars"]["maxMagnitude"],
                17.0
            );
            assert_eq!(status(Some(mirror.path()))["objects"]["available"], false);
        });
    }
}
