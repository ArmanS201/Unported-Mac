// SPDX-License-Identifier: GPL-3.0-or-later
// Clean C bridge to a Vulkan device brought up on MoltenVK (Vulkan→Metal).
// Swift imports this header; all Vulkan types stay hidden in vkbridge.c so the
// Swift side never depends on hand-declared Vulkan struct layouts.
#ifndef UNPORTED_VKBRIDGE_H
#define UNPORTED_VKBRIDGE_H

typedef struct UnportedVkContext UnportedVkContext;

// Brings up Vulkan via the MoltenVK dylib at `moltenvk_dylib_path`:
// instance → physical device → graphics queue family → logical device → queue.
// Returns NULL on any failure.
UnportedVkContext* unported_vk_create(const char* moltenvk_dylib_path);

// Name of the selected GPU (e.g. "Apple M4"), or "" if unavailable.
const char* unported_vk_device_name(UnportedVkContext* ctx);

// Index of the graphics queue family selected.
unsigned unported_vk_graphics_queue_family(UnportedVkContext* ctx);

// --- Stage 4: libretro Vulkan HW-render negotiation ------------------------
// SCAFFOLDING. The structs/wiring below are ABI-correct and compile, and share
// our VkInstance/VkDevice/queue with a HW-render core. NOT finished: the frame
// synchronization is minimal (single image, no fences) and the rendered VkImage
// is only *stored*, not yet displayed (that, plus real sync, is stage 5). None
// of this is verified against a running core.

// Run the core's device-creation negotiation, if it provided one (else keep our
// own device). `negotiation_iface` is the core's
// retro_hw_render_context_negotiation_interface_vulkan*, or NULL. Returns 1 on ok.
int unported_vk_negotiate(UnportedVkContext* ctx, const void* negotiation_iface);

// The retro_hw_render_interface_vulkan* to hand back to the core via
// GET_HW_RENDER_INTERFACE. Filled with our handles + frontend callbacks.
const void* unported_vk_render_interface(UnportedVkContext* ctx);

// The Vulkan API version (major<<22|minor<<12) the core asked for, recorded so
// the frontend can honor it; informational for now.
void unported_vk_set_requested_version(UnportedVkContext* ctx, unsigned major, unsigned minor);

// Inspect the core's retro_hw_render_callback (raw pointer). Returns 1 if it
// requests Vulkan — and records its context_reset/destroy callbacks + version —
// else 0 (frontend then refuses HW render and the core falls back to software).
int unported_vk_accept_hw_render(UnportedVkContext* ctx, void* hw_render_callback);

// Invoke the core's context_reset (call once the shared device is ready).
void unported_vk_invoke_context_reset(UnportedVkContext* ctx);

// Stage-5 crux probe: create a VkImage and fetch its backing MTLTexture via
// MoltenVK. Returns 1 (and the texture's dimensions) if the Vulkan→Metal bridge
// works — this is the assumption the entire HW-render display path rests on.
int unported_vk_probe_metal_interop(UnportedVkContext* ctx, unsigned* out_w, unsigned* out_h);

// Stage 5: the MTLTexture (as void* id<MTLTexture>) for the frame the core last
// handed us via set_image, or NULL. Used to display the HW-rendered frame in a
// CAMetalLayer. NOTE: depends on the core's image being Metal-exportable —
// unverified against a real core.
void* unported_vk_current_metal_texture(UnportedVkContext* ctx);

void unported_vk_destroy(UnportedVkContext* ctx);

#endif
