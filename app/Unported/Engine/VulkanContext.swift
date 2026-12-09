// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Swift wrapper over the C Vulkan bridge (vkbridge.h): a Vulkan device brought
/// up on MoltenVK (Vulkan→Metal). This is the foundation the libretro Vulkan
/// hardware-render path (next stage) builds on — sharing this VkInstance/VkDevice
/// with a HW-render core via `retro_hw_render_interface_vulkan`.
///
/// Stage 3: device + graphics queue bring-up. Verified standalone in arm64 (the
/// bridge enumerates and creates a device on the Apple GPU). Not yet wired into
/// the emulator run loop — that's the HW-render negotiation stage.
final class VulkanContext {
    private let handle: OpaquePointer
    /// The underlying `UnportedVkContext*`, passed to LibretroCore for HW-render negotiation.
    var rawHandle: OpaquePointer { handle }
    let deviceName: String
    let graphicsQueueFamily: UInt32

    /// Bring up Vulkan from a MoltenVK dylib path. Returns nil on any failure.
    init?(moltenVKPath: String) {
        guard let h = unported_vk_create(moltenVKPath) else { return nil }
        handle = h
        deviceName = String(cString: unported_vk_device_name(h))
        graphicsQueueFamily = unported_vk_graphics_queue_family(h)
    }

    deinit { unported_vk_destroy(handle) }

    /// Fetch MoltenVK if needed, then bring up the Vulkan device.
    @MainActor
    static func make() async -> VulkanContext? {
        guard let dylib = await MoltenVKManager.shared.ensure() else { return nil }
        return VulkanContext(moltenVKPath: dylib.path)
    }
}
