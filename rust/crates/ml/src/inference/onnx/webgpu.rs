#[cfg(target_os = "android")]
use std::sync::OnceLock;
#[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
use std::sync::atomic::{AtomicBool, Ordering};

use crate::inference::canary::CrashCanaryConfig;

// Keep the on-disk filename prefix stable so previously quarantined devices
// stay quarantined across upgrades; bump to retry quarantined devices after
// major runtime or driver changes.
pub(super) const WEBGPU_CANARY: CrashCanaryConfig = CrashCanaryConfig {
    file_prefix: ".ente-webgpu-canary-v1.",
    label: "WebGPU",
    check_legacy_subdirs: true,
};

#[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
static WEBGPU_ENABLED: AtomicBool = AtomicBool::new(false);

pub(crate) fn set_enabled(enabled: bool) {
    #[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
    WEBGPU_ENABLED.store(enabled, Ordering::Relaxed);
    #[cfg(not(any(target_os = "android", target_os = "linux", target_os = "windows")))]
    let _ = enabled;
}

#[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
pub(super) fn is_enabled() -> bool {
    WEBGPU_ENABLED.load(Ordering::Relaxed)
}

// Chromium's `gpu/config/webgpu_blocklist_impl.cc` Android 12+ policy as of
// 2026-07, minus ARM; revisit with pinned ONNX Runtime or Dawn upgrades.
// Leaving out ARM is temporary: Mali GPUs fail or hang on WebGPU inference
// with the current ONNX Runtime (ente/ente#14485). Add ARM back once ONNX
// Runtime fixes WebGPU on Mali, and bump `WEBGPU_CANARY.file_prefix` so quarantined
// devices retry.
#[cfg(any(target_os = "android", test))]
const ALLOWLISTED_VULKAN_VENDOR_IDS: [u32; 2] = [
    0x5143, // Qualcomm (Adreno)
    0x8086, // Intel
];

// Dawn chooses independently, so every enumerated adapter must be allowlisted.
#[cfg(any(target_os = "android", test))]
fn vendors_allowlisted(vendor_ids: &[u32]) -> bool {
    !vendor_ids.is_empty()
        && vendor_ids
            .iter()
            .all(|vendor_id| ALLOWLISTED_VULKAN_VENDOR_IDS.contains(vendor_id))
}

#[cfg(target_os = "android")]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(super) enum AdapterCheck {
    Allowed,
    Denied,
    // Probe failures count toward quarantine; policy denials do not.
    Failed,
}

// Must run inside an armed canary because this is the first Vulkan driver
// access.
#[cfg(target_os = "android")]
pub(super) fn check_adapter() -> AdapterCheck {
    static VERDICT: OnceLock<AdapterCheck> = OnceLock::new();
    *VERDICT.get_or_init(|| match probe_vulkan_vendor_ids() {
        Ok(vendor_ids) => {
            let allowed = vendors_allowlisted(&vendor_ids);
            log::info!(
                "Vulkan adapter vendor IDs {vendor_ids:#06x?}; WebGPU allowlisted: {allowed}"
            );
            if allowed {
                AdapterCheck::Allowed
            } else {
                AdapterCheck::Denied
            }
        }
        Err(error) => {
            log::warn!("Vulkan adapter probe failed: {error}");
            AdapterCheck::Failed
        }
    })
}

#[cfg(target_os = "android")]
#[expect(
    unsafe_code,
    reason = "Probe Vulkan device vendors through ash's unsafe API"
)]
fn probe_vulkan_vendor_ids() -> Result<Vec<u32>, String> {
    use ash::vk;

    // SAFETY: loads Android's system Vulkan loader and keeps it alive through
    // instance destruction.
    let entry = unsafe { ash::Entry::load() }
        .map_err(|error| format!("loading Vulkan loader failed: {error}"))?;
    // SAFETY: the default Vulkan 1.0 instance description is valid.
    let instance = unsafe { entry.create_instance(&vk::InstanceCreateInfo::default(), None) }
        .map_err(|error| format!("creating Vulkan instance failed: {error}"))?;
    // SAFETY: `instance` is live and is destroyed below before returning.
    let vendor_ids = unsafe { instance.enumerate_physical_devices() }
        .map(|devices| {
            devices
                .iter()
                // SAFETY: each handle was just enumerated from `instance`.
                .map(|&device| unsafe { instance.get_physical_device_properties(device) }.vendor_id)
                .collect::<Vec<u32>>()
        })
        .map_err(|error| format!("enumerating Vulkan devices failed: {error}"));
    // SAFETY: created above, no child objects outlive it.
    unsafe { instance.destroy_instance(None) };
    vendor_ids
}

#[cfg(test)]
mod tests {
    use super::vendors_allowlisted;

    #[test]
    fn allowlists_qualcomm_and_intel() {
        assert!(vendors_allowlisted(&[0x5143]), "Qualcomm");
        assert!(vendors_allowlisted(&[0x8086]), "Intel");
    }

    #[test]
    fn denies_arm_mali_and_immortalis() {
        assert!(!vendors_allowlisted(&[0x13B5]));
    }

    #[test]
    fn denies_vendors_chromium_does_not_ship_webgpu_to_on_android_12() {
        assert!(!vendors_allowlisted(&[0x1010]), "Imagination/PowerVR");
        assert!(!vendors_allowlisted(&[0x144D]), "Samsung Xclipse");
        assert!(!vendors_allowlisted(&[0x10DE]), "NVIDIA");
        assert!(!vendors_allowlisted(&[0x1AE0]), "Google SwiftShader");
        assert!(!vendors_allowlisted(&[0x10005]), "Mesa llvmpipe");
        assert!(!vendors_allowlisted(&[0]));
    }

    #[test]
    fn denies_when_any_adapter_is_not_allowlisted() {
        assert!(!vendors_allowlisted(&[0x5143, 0x1AE0]));
        assert!(!vendors_allowlisted(&[0x1010, 0x13B5]));
    }

    #[test]
    fn allows_when_every_adapter_is_allowlisted() {
        assert!(vendors_allowlisted(&[0x5143, 0x8086]));
    }

    #[test]
    fn denies_when_no_adapters_are_enumerated() {
        assert!(!vendors_allowlisted(&[]));
    }
}
