// SPDX-License-Identifier: GPL-3.0-or-later
// Vulkan device bring-up on MoltenVK. Hand-declares the minimal Vulkan ABI we
// need (C layout is well-defined, unlike Swift structs) and dlopens MoltenVK so
// we don't link against a Vulkan SDK at build time.
#include "vkbridge.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <dlfcn.h>
#include <pthread.h>

// --- Minimal Vulkan ABI ----------------------------------------------------
typedef int32_t  VkResult;
typedef uint32_t VkFlags;
typedef void* VkInstance;
typedef void* VkPhysicalDevice;
typedef void* VkDevice;
typedef void* VkQueue;
typedef void (*PFN_vkVoidFunction)(void);

#define VK_SUCCESS 0
#define VK_STRUCTURE_TYPE_APPLICATION_INFO       0
#define VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO   1
#define VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO 2
#define VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO     3
#define VK_QUEUE_GRAPHICS_BIT 0x00000001
#define VK_MAX_PHYSICAL_DEVICE_NAME_SIZE 256

typedef struct {
    uint32_t sType; const void* pNext;
    const char* pApplicationName; uint32_t applicationVersion;
    const char* pEngineName; uint32_t engineVersion; uint32_t apiVersion;
} VkApplicationInfo;

typedef struct {
    uint32_t sType; const void* pNext; VkFlags flags;
    const VkApplicationInfo* pApplicationInfo;
    uint32_t enabledLayerCount; const char* const* ppEnabledLayerNames;
    uint32_t enabledExtensionCount; const char* const* ppEnabledExtensionNames;
} VkInstanceCreateInfo;

typedef struct { uint32_t width, height, depth; } VkExtent3D;
typedef struct {
    VkFlags queueFlags; uint32_t queueCount; uint32_t timestampValidBits;
    VkExtent3D minImageTransferGranularity;
} VkQueueFamilyProperties;

typedef struct {
    uint32_t sType; const void* pNext; VkFlags flags;
    uint32_t queueFamilyIndex; uint32_t queueCount; const float* pQueuePriorities;
} VkDeviceQueueCreateInfo;

typedef struct {
    uint32_t sType; const void* pNext; VkFlags flags;
    uint32_t queueCreateInfoCount; const VkDeviceQueueCreateInfo* pQueueCreateInfos;
    uint32_t enabledLayerCount; const char* const* ppEnabledLayerNames;
    uint32_t enabledExtensionCount; const char* const* ppEnabledExtensionNames;
    const void* pEnabledFeatures;
} VkDeviceCreateInfo;

// VkPhysicalDeviceProperties: exact head, then an over-sized tail for the rest
// (limits/sparse) so vkGetPhysicalDeviceProperties has room to write.
typedef struct {
    uint32_t apiVersion, driverVersion, vendorID, deviceID, deviceType;
    char deviceName[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
    uint8_t tail[1100];
} VkPhysicalDeviceProperties;

typedef PFN_vkVoidFunction (*PFN_vkGetInstanceProcAddr)(VkInstance, const char*);
typedef VkResult (*PFN_vkCreateInstance)(const VkInstanceCreateInfo*, const void*, VkInstance*);
typedef VkResult (*PFN_vkEnumeratePhysicalDevices)(VkInstance, uint32_t*, VkPhysicalDevice*);
typedef void (*PFN_vkGetPhysicalDeviceProperties)(VkPhysicalDevice, VkPhysicalDeviceProperties*);
typedef void (*PFN_vkGetPhysicalDeviceQueueFamilyProperties)(VkPhysicalDevice, uint32_t*, VkQueueFamilyProperties*);
typedef VkResult (*PFN_vkCreateDevice)(VkPhysicalDevice, const VkDeviceCreateInfo*, const void*, VkDevice*);
typedef void (*PFN_vkGetDeviceQueue)(VkDevice, uint32_t, uint32_t, VkQueue*);
typedef void (*PFN_vkDestroyDevice)(VkDevice, const void*);
typedef void (*PFN_vkDestroyInstance)(VkInstance, const void*);
typedef PFN_vkVoidFunction (*PFN_vkGetDeviceProcAddr)(VkDevice, const char*);

// --- libretro Vulkan HW-render ABI (libretro_vulkan.h subset) --------------
typedef uint64_t VkImage_t;       // non-dispatchable handles are uint64 on 64-bit
typedef uint64_t VkImageView_t;
typedef uint64_t VkSemaphore_t;
typedef void* VkCommandBuffer_t;  // dispatchable

typedef struct { uint32_t r, g, b, a; } VkComponentMapping;
typedef struct { uint32_t aspectMask, baseMipLevel, levelCount, baseArrayLayer, layerCount; } VkImageSubresourceRange;
typedef struct {
    uint32_t sType; const void* pNext; uint32_t flags;
    VkImage_t image; uint32_t viewType; uint32_t format;
    VkComponentMapping components; VkImageSubresourceRange subresourceRange;
} VkImageViewCreateInfo;

typedef struct {
    VkImageView_t image_view; uint32_t image_layout; VkImageViewCreateInfo create_info;
} retro_vulkan_image;

typedef struct {
    VkPhysicalDevice gpu; VkDevice device; VkQueue queue; uint32_t queue_family_index;
    VkQueue presentation_queue; uint32_t presentation_queue_family_index;
} retro_vulkan_context;

typedef _Bool (*PFN_retro_create_device)(retro_vulkan_context*, VkInstance, VkPhysicalDevice,
    uint64_t /*VkSurfaceKHR*/, PFN_vkGetInstanceProcAddr,
    const char**, unsigned, const char**, unsigned, const void* /*features*/);

typedef struct {
    uint32_t interface_type; uint32_t interface_version;
    const void* (*get_application_info)(void);
    PFN_retro_create_device create_device;
    void (*destroy_device)(void);
} retro_hw_render_context_negotiation_interface_vulkan;

typedef struct {
    uint32_t interface_type; uint32_t interface_version;
    void* handle;
    VkInstance instance; VkPhysicalDevice gpu; VkDevice device;
    PFN_vkGetDeviceProcAddr get_device_proc_addr;
    PFN_vkGetInstanceProcAddr get_instance_proc_addr;
    VkQueue queue; uint32_t queue_index;   // header order: queue THEN queue_index
    void (*set_image)(void*, const retro_vulkan_image*, uint32_t, const VkSemaphore_t*, uint32_t);
    uint32_t (*get_sync_index)(void*);
    uint32_t (*get_sync_index_mask)(void*);
    void (*set_command_buffers)(void*, uint32_t, const VkCommandBuffer_t*);
    void (*wait_sync_index)(void*);
    void (*lock_queue)(void*);
    void (*unlock_queue)(void*);
    void (*set_signal_semaphore)(void*, VkSemaphore_t);
} retro_hw_render_interface_vulkan;

#define RETRO_HW_RENDER_INTERFACE_VULKAN 0
#define RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION 5
#define RETRO_HW_CONTEXT_VULKAN 6

// retro_hw_render_callback (libretro.h) — the core hands this to SET_HW_RENDER.
typedef struct {
    uint32_t context_type;
    void (*context_reset)(void);
    uintptr_t (*get_current_framebuffer)(void);
    void* (*get_proc_address)(const char*);
    _Bool depth, stencil, bottom_left_origin;
    unsigned version_major, version_minor;
    _Bool cache_context;
    void (*context_destroy)(void);
    _Bool debug_context;
} retro_hw_render_callback;

// --- Context ---------------------------------------------------------------
struct UnportedVkContext {
    void* dl;
    PFN_vkGetInstanceProcAddr gipa;
    VkInstance instance;
    VkPhysicalDevice physicalDevice;
    VkDevice device;
    VkQueue queue;
    uint32_t graphicsQueueFamily;
    char deviceName[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];

    // HW-render state (stage 4 scaffolding).
    retro_hw_render_interface_vulkan render_iface;
    retro_vulkan_image current_image; int has_image;
    VkSemaphore_t signal_semaphore;
    uint32_t sync_index;
    pthread_mutex_t queue_mutex;
    unsigned req_major, req_minor;
    void (*ctx_reset)(void);
    void (*ctx_destroy)(void);
    void* export_objs_fn;   // cached PFN_vkExportMetalObjectsEXT (resolved lazily)
};

UnportedVkContext* unported_vk_create(const char* path) {
    UnportedVkContext* c = (UnportedVkContext*)calloc(1, sizeof(UnportedVkContext));
    if (!c) return NULL;
    pthread_mutex_init(&c->queue_mutex, NULL);

    c->dl = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!c->dl) { pthread_mutex_destroy(&c->queue_mutex); free(c); return NULL; }
    c->gipa = (PFN_vkGetInstanceProcAddr)dlsym(c->dl, "vkGetInstanceProcAddr");
    if (!c->gipa) { unported_vk_destroy(c); return NULL; }

    // Instance. We load MoltenVK directly (no loader), so the portability
    // *enumeration* instance extension isn't available or needed.
    PFN_vkCreateInstance createInstance = (PFN_vkCreateInstance)c->gipa(NULL, "vkCreateInstance");
    if (!createInstance) { unported_vk_destroy(c); return NULL; }

    VkApplicationInfo app; memset(&app, 0, sizeof app);
    app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    app.apiVersion = (1u << 22) | (1u << 12); // 1.1
    VkInstanceCreateInfo ici; memset(&ici, 0, sizeof ici);
    ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ici.pApplicationInfo = &app;
    if (createInstance(&ici, NULL, &c->instance) != VK_SUCCESS || !c->instance) {
        unported_vk_destroy(c); return NULL;
    }

    PFN_vkEnumeratePhysicalDevices enumDev =
        (PFN_vkEnumeratePhysicalDevices)c->gipa(c->instance, "vkEnumeratePhysicalDevices");
    PFN_vkGetPhysicalDeviceProperties getProps =
        (PFN_vkGetPhysicalDeviceProperties)c->gipa(c->instance, "vkGetPhysicalDeviceProperties");
    PFN_vkGetPhysicalDeviceQueueFamilyProperties getQFP =
        (PFN_vkGetPhysicalDeviceQueueFamilyProperties)c->gipa(c->instance, "vkGetPhysicalDeviceQueueFamilyProperties");
    if (!enumDev || !getProps || !getQFP) { unported_vk_destroy(c); return NULL; }

    uint32_t devCount = 0;
    enumDev(c->instance, &devCount, NULL);
    if (devCount == 0) { unported_vk_destroy(c); return NULL; }
    VkPhysicalDevice devs[8];
    if (devCount > 8) devCount = 8;
    enumDev(c->instance, &devCount, devs);
    c->physicalDevice = devs[0];

    VkPhysicalDeviceProperties props; memset(&props, 0, sizeof props);
    getProps(c->physicalDevice, &props);
    strncpy(c->deviceName, props.deviceName, VK_MAX_PHYSICAL_DEVICE_NAME_SIZE - 1);

    // Find a graphics-capable queue family.
    uint32_t qfCount = 0;
    getQFP(c->physicalDevice, &qfCount, NULL);
    if (qfCount == 0) { unported_vk_destroy(c); return NULL; }
    VkQueueFamilyProperties* qfp = (VkQueueFamilyProperties*)calloc(qfCount, sizeof(VkQueueFamilyProperties));
    getQFP(c->physicalDevice, &qfCount, qfp);
    int gfx = -1;
    for (uint32_t i = 0; i < qfCount; i++) {
        if (qfp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) { gfx = (int)i; break; }
    }
    free(qfp);
    if (gfx < 0) { unported_vk_destroy(c); return NULL; }
    c->graphicsQueueFamily = (uint32_t)gfx;

    // Logical device. MoltenVK requires VK_KHR_portability_subset to be enabled
    // when the physical device exposes it (it does), per the Vulkan spec.
    PFN_vkCreateDevice createDevice = (PFN_vkCreateDevice)c->gipa(c->instance, "vkCreateDevice");
    if (!createDevice) { unported_vk_destroy(c); return NULL; }
    float priority = 1.0f;
    VkDeviceQueueCreateInfo qci; memset(&qci, 0, sizeof qci);
    qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
    qci.queueFamilyIndex = c->graphicsQueueFamily;
    qci.queueCount = 1;
    qci.pQueuePriorities = &priority;
    // VK_EXT_metal_objects lets us pull an MTLTexture out of a VkImage for display.
    const char* devExtsBoth[]  = { "VK_KHR_portability_subset", "VK_EXT_metal_objects" };
    const char* devExtsMetal[] = { "VK_EXT_metal_objects" };
    VkDeviceCreateInfo dci; memset(&dci, 0, sizeof dci);
    dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
    dci.queueCreateInfoCount = 1;
    dci.pQueueCreateInfos = &qci;
    dci.enabledExtensionCount = 2;
    dci.ppEnabledExtensionNames = devExtsBoth;
    if (createDevice(c->physicalDevice, &dci, NULL, &c->device) != VK_SUCCESS || !c->device) {
        // Retry WITHOUT portability, but NEVER drop VK_EXT_metal_objects: the whole
        // display path exports the frame's MTLTexture through it. A device that
        // silently lacks it would render to a black screen, not fail loudly.
        dci.enabledExtensionCount = 1;
        dci.ppEnabledExtensionNames = devExtsMetal;
        if (createDevice(c->physicalDevice, &dci, NULL, &c->device) != VK_SUCCESS || !c->device) {
            unported_vk_destroy(c); return NULL;
        }
    }

    PFN_vkGetDeviceQueue getQueue = (PFN_vkGetDeviceQueue)c->gipa(c->instance, "vkGetDeviceQueue");
    if (getQueue) getQueue(c->device, c->graphicsQueueFamily, 0, &c->queue);

    return c;
}

const char* unported_vk_device_name(UnportedVkContext* ctx) { return ctx ? ctx->deviceName : ""; }
unsigned unported_vk_graphics_queue_family(UnportedVkContext* ctx) { return ctx ? ctx->graphicsQueueFamily : 0; }

// --- HW-render interface callbacks (frontend side) -------------------------
// STUB-level synchronization: single image, no fences/semaphore waits yet. Real
// double/triple-buffered sync + display is stage 5 and needs core testing.
static void cb_set_image(void* h, const retro_vulkan_image* img, uint32_t n,
                         const VkSemaphore_t* sems, uint32_t srcqf) {
    (void)n; (void)sems; (void)srcqf;
    UnportedVkContext* c = (UnportedVkContext*)h;
    if (c && img) {
        // Written from the core's render thread; read on the main thread in
        // unported_vk_current_metal_texture — guard the shared image under the mutex.
        pthread_mutex_lock(&c->queue_mutex);
        c->current_image = *img; c->has_image = 1;
        pthread_mutex_unlock(&c->queue_mutex);
    }
}
static uint32_t cb_get_sync_index(void* h) { return h ? ((UnportedVkContext*)h)->sync_index : 0; }
static uint32_t cb_get_sync_index_mask(void* h) { (void)h; return 0x1; } // single buffer (stub)
static void cb_set_command_buffers(void* h, uint32_t n, const VkCommandBuffer_t* cmd) { (void)h; (void)n; (void)cmd; }
static void cb_wait_sync_index(void* h) { (void)h; } // no fence yet (stub)
static void cb_lock_queue(void* h) { if (h) pthread_mutex_lock(&((UnportedVkContext*)h)->queue_mutex); }
static void cb_unlock_queue(void* h) { if (h) pthread_mutex_unlock(&((UnportedVkContext*)h)->queue_mutex); }
static void cb_set_signal_semaphore(void* h, VkSemaphore_t s) { if (h) ((UnportedVkContext*)h)->signal_semaphore = s; }

void unported_vk_set_requested_version(UnportedVkContext* ctx, unsigned major, unsigned minor) {
    if (ctx) { ctx->req_major = major; ctx->req_minor = minor; }
}

int unported_vk_accept_hw_render(UnportedVkContext* ctx, void* cbp) {
    if (!ctx || !cbp) return 0;
    retro_hw_render_callback* cb = (retro_hw_render_callback*)cbp;
    if (cb->context_type != RETRO_HW_CONTEXT_VULKAN) return 0;
    ctx->ctx_reset = cb->context_reset;
    ctx->ctx_destroy = cb->context_destroy;
    ctx->req_major = cb->version_major;
    ctx->req_minor = cb->version_minor;
    return 1;
}

void unported_vk_invoke_context_reset(UnportedVkContext* ctx) {
    if (ctx && ctx->ctx_reset) ctx->ctx_reset();
}

// --- Stage-5 crux: Vulkan → Metal interop probe ----------------------------
typedef uint64_t VkDeviceMemory_t;
typedef struct { uint64_t size; uint64_t alignment; uint32_t memoryTypeBits; } VkMemoryRequirements;
typedef struct { uint32_t propertyFlags; uint32_t heapIndex; } VkMemoryType_t;
typedef struct { uint64_t size; uint32_t flags; } VkMemoryHeap_t;
typedef struct {
    uint32_t memoryTypeCount; VkMemoryType_t memoryTypes[32];
    uint32_t memoryHeapCount; VkMemoryHeap_t memoryHeaps[16];
} VkPhysicalDeviceMemoryProperties;
typedef struct {
    uint32_t sType; const void* pNext; uint32_t flags;
    uint32_t imageType; uint32_t format; VkExtent3D extent;
    uint32_t mipLevels; uint32_t arrayLayers; uint32_t samples;
    uint32_t tiling; uint32_t usage; uint32_t sharingMode;
    uint32_t queueFamilyIndexCount; const uint32_t* pQueueFamilyIndices;
    uint32_t initialLayout;
} VkImageCreateInfo;
typedef struct { uint32_t sType; const void* pNext; uint64_t allocationSize; uint32_t memoryTypeIndex; } VkMemoryAllocateInfo;

typedef int32_t (*PFN_vkCreateImage)(VkDevice, const VkImageCreateInfo*, const void*, VkImage_t*);
typedef void (*PFN_vkGetImageMemoryRequirements)(VkDevice, VkImage_t, VkMemoryRequirements*);
typedef void (*PFN_vkGetPhysicalDeviceMemoryProperties)(VkPhysicalDevice, VkPhysicalDeviceMemoryProperties*);
typedef int32_t (*PFN_vkAllocateMemory)(VkDevice, const VkMemoryAllocateInfo*, const void*, VkDeviceMemory_t*);
typedef int32_t (*PFN_vkBindImageMemory)(VkDevice, VkImage_t, VkDeviceMemory_t, uint64_t);
typedef void (*PFN_vkDestroyImage)(VkDevice, VkImage_t, const void*);
typedef void (*PFN_vkFreeMemory)(VkDevice, VkDeviceMemory_t, const void*);

// VK_EXT_metal_objects (export a VkImage's backing MTLTexture).
typedef struct { uint32_t sType; const void* pNext; uint32_t exportObjectType; } VkExportMetalObjectCreateInfoEXT;
typedef struct {
    uint32_t sType; const void* pNext;
    VkImage_t image; VkImageView_t imageView; uint64_t bufferView; uint32_t plane;
    void* mtlTexture;   // id<MTLTexture> output
} VkExportMetalTextureInfoEXT;
typedef struct { uint32_t sType; const void* pNext; } VkExportMetalObjectsInfoEXT;
typedef void (*PFN_vkExportMetalObjectsEXT)(VkDevice, VkExportMetalObjectsInfoEXT*);
#define VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECT_CREATE_INFO_EXT 1000311000
#define VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECTS_INFO_EXT       1000311001
#define VK_STRUCTURE_TYPE_EXPORT_METAL_TEXTURE_INFO_EXT       1000311006
#define VK_EXPORT_METAL_OBJECT_TYPE_METAL_TEXTURE_BIT_EXT     0x8
#define VK_IMAGE_ASPECT_COLOR_BIT 0x1

#include <objc/message.h>
#include <objc/runtime.h>

// Export the MTLTexture backing a VkImage via VK_EXT_metal_objects. Returns the
// id<MTLTexture> (as void*) or NULL. The image must have been created exportable.
static void* unported_export_mtl_texture(UnportedVkContext* ctx, VkImage_t image) {
    if (!ctx || !ctx->device || !image) return NULL;
    // Resolve the proc address once and cache it — this runs per displayed frame.
    if (!ctx->export_objs_fn) {
        ctx->export_objs_fn = (void*)ctx->gipa(ctx->instance, "vkExportMetalObjectsEXT");
    }
    PFN_vkExportMetalObjectsEXT exportObjs = (PFN_vkExportMetalObjectsEXT)ctx->export_objs_fn;
    if (!exportObjs) return NULL;
    VkExportMetalTextureInfoEXT ti; memset(&ti, 0, sizeof ti);
    ti.sType = VK_STRUCTURE_TYPE_EXPORT_METAL_TEXTURE_INFO_EXT;
    ti.image = image;
    ti.plane = VK_IMAGE_ASPECT_COLOR_BIT;
    VkExportMetalObjectsInfoEXT oi; memset(&oi, 0, sizeof oi);
    oi.sType = VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECTS_INFO_EXT;
    oi.pNext = &ti;
    exportObjs(ctx->device, &oi);
    return ti.mtlTexture;
}

int unported_vk_probe_metal_interop(UnportedVkContext* ctx, unsigned* out_w, unsigned* out_h) {
    if (!ctx || !ctx->device) return 0;
    PFN_vkGetInstanceProcAddr g = ctx->gipa;
    PFN_vkCreateImage createImage = (PFN_vkCreateImage)g(ctx->instance, "vkCreateImage");
    PFN_vkGetImageMemoryRequirements getReq = (PFN_vkGetImageMemoryRequirements)g(ctx->instance, "vkGetImageMemoryRequirements");
    PFN_vkGetPhysicalDeviceMemoryProperties getMemProps = (PFN_vkGetPhysicalDeviceMemoryProperties)g(ctx->instance, "vkGetPhysicalDeviceMemoryProperties");
    PFN_vkAllocateMemory allocMem = (PFN_vkAllocateMemory)g(ctx->instance, "vkAllocateMemory");
    PFN_vkBindImageMemory bindMem = (PFN_vkBindImageMemory)g(ctx->instance, "vkBindImageMemory");
    PFN_vkDestroyImage destroyImage = (PFN_vkDestroyImage)g(ctx->instance, "vkDestroyImage");
    PFN_vkFreeMemory freeMem = (PFN_vkFreeMemory)g(ctx->instance, "vkFreeMemory");
    if (!createImage || !getReq || !getMemProps || !allocMem || !bindMem) return 0;

    // Mark the image as Metal-texture-exportable.
    VkExportMetalObjectCreateInfoEXT expCI; memset(&expCI, 0, sizeof expCI);
    expCI.sType = VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECT_CREATE_INFO_EXT;
    expCI.exportObjectType = VK_EXPORT_METAL_OBJECT_TYPE_METAL_TEXTURE_BIT_EXT;

    VkImageCreateInfo ici; memset(&ici, 0, sizeof ici);
    ici.sType = 14;                       // VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
    ici.pNext = &expCI;
    ici.imageType = 1;                    // VK_IMAGE_TYPE_2D
    ici.format = 44;                      // VK_FORMAT_B8G8R8A8_UNORM
    ici.extent.width = 64; ici.extent.height = 64; ici.extent.depth = 1;
    ici.mipLevels = 1; ici.arrayLayers = 1;
    ici.samples = 1;                      // VK_SAMPLE_COUNT_1_BIT
    ici.tiling = 0;                       // VK_IMAGE_TILING_OPTIMAL
    ici.usage = 0x10 | 0x4;               // COLOR_ATTACHMENT | SAMPLED
    ici.sharingMode = 0; ici.initialLayout = 0;

    VkImage_t image = 0;
    if (createImage(ctx->device, &ici, NULL, &image) != 0 || !image) return 0;

    VkMemoryRequirements req; memset(&req, 0, sizeof req);
    getReq(ctx->device, image, &req);
    VkPhysicalDeviceMemoryProperties mp; memset(&mp, 0, sizeof mp);
    getMemProps(ctx->physicalDevice, &mp);
    int typeIndex = -1;
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        if (req.memoryTypeBits & (1u << i)) { typeIndex = (int)i; break; }
    }
    int ok = 0;
    if (typeIndex >= 0) {
        VkMemoryAllocateInfo mai; memset(&mai, 0, sizeof mai);
        mai.sType = 5;                    // VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        mai.allocationSize = req.size;
        mai.memoryTypeIndex = (uint32_t)typeIndex;
        VkDeviceMemory_t mem = 0;
        if (allocMem(ctx->device, &mai, NULL, &mem) == 0 && mem) {
            if (bindMem(ctx->device, image, mem, 0) == 0) {
                void* tex = unported_export_mtl_texture(ctx, image);
                if (tex) {
                    // Query MTLTexture.width / .height via the Obj-C runtime.
                    typedef unsigned long (*WHFn)(void*, SEL);
                    WHFn msg = (WHFn)objc_msgSend;
                    unsigned long w = msg(tex, sel_registerName("width"));
                    unsigned long h = msg(tex, sel_registerName("height"));
                    if (out_w) *out_w = (unsigned)w;
                    if (out_h) *out_h = (unsigned)h;
                    ok = (w > 0 && h > 0) ? 1 : 0;
                }
            }
            if (freeMem) freeMem(ctx->device, mem, NULL);
        }
    }
    if (destroyImage) destroyImage(ctx->device, image, NULL);
    return ok;
}

void* unported_vk_current_metal_texture(UnportedVkContext* ctx) {
    if (!ctx) return NULL;
    // Snapshot the core-thread-written image under the mutex, then export outside
    // the lock. NOTE: the returned id<MTLTexture> is owned by the VkImage (per
    // VK_EXT_metal_objects) — the caller must NOT release it, and must treat it as
    // valid only until the core recycles that image (single-buffer stub today).
    pthread_mutex_lock(&ctx->queue_mutex);
    int have = ctx->has_image;
    VkImage_t image = have ? ctx->current_image.create_info.image : 0;
    pthread_mutex_unlock(&ctx->queue_mutex);
    if (!have || !image) return NULL;
    return unported_export_mtl_texture(ctx, image);
}

int unported_vk_negotiate(UnportedVkContext* ctx, const void* negf) {
    if (!ctx) return 0;
    if (!negf) return 1; // no negotiation interface → keep our default device
    const retro_hw_render_context_negotiation_interface_vulkan* n = negf;
    if (n->interface_type != 0) return 1;   // not the Vulkan negotiation interface
    if (!n->create_device) return 1;
    retro_vulkan_context vc; memset(&vc, 0, sizeof vc);
    // Require VK_EXT_metal_objects on the device the core creates, so we can pull
    // its frame's MTLTexture for display (the frontend dictates required exts here).
    const char* reqExts[] = { "VK_EXT_metal_objects" };
    _Bool ok = n->create_device(&vc, ctx->instance, ctx->physicalDevice, 0,
                                ctx->gipa, reqExts, 1, NULL, 0, NULL);
    if (ok && vc.device) {
        // Adopt the core's device/queue; destroy the default one we made first.
        if (vc.device != ctx->device && ctx->device) {
            PFN_vkDestroyDevice dd = (PFN_vkDestroyDevice)ctx->gipa(ctx->instance, "vkDestroyDevice");
            if (dd) dd(ctx->device, NULL);
        }
        ctx->device = vc.device;
        ctx->queue = vc.queue;
        ctx->graphicsQueueFamily = vc.queue_family_index;
        if (vc.gpu) ctx->physicalDevice = vc.gpu;
    }
    return ok ? 1 : 0;
}

const void* unported_vk_render_interface(UnportedVkContext* ctx) {
    if (!ctx) return NULL;
    retro_hw_render_interface_vulkan* r = &ctx->render_iface;
    memset(r, 0, sizeof *r);
    r->interface_type = RETRO_HW_RENDER_INTERFACE_VULKAN;
    r->interface_version = RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION;
    r->handle = ctx;
    r->instance = ctx->instance;
    r->gpu = ctx->physicalDevice;
    r->device = ctx->device;
    r->get_instance_proc_addr = ctx->gipa;
    r->get_device_proc_addr = (PFN_vkGetDeviceProcAddr)ctx->gipa(ctx->instance, "vkGetDeviceProcAddr");
    r->queue_index = ctx->graphicsQueueFamily;
    r->queue = ctx->queue;
    r->set_image = cb_set_image;
    r->get_sync_index = cb_get_sync_index;
    r->get_sync_index_mask = cb_get_sync_index_mask;
    r->set_command_buffers = cb_set_command_buffers;
    r->wait_sync_index = cb_wait_sync_index;
    r->lock_queue = cb_lock_queue;
    r->unlock_queue = cb_unlock_queue;
    r->set_signal_semaphore = cb_set_signal_semaphore;
    return r;
}

void unported_vk_destroy(UnportedVkContext* ctx) {
    if (!ctx) return;
    if (ctx->device && ctx->gipa) {
        PFN_vkDestroyDevice dd = (PFN_vkDestroyDevice)ctx->gipa(ctx->instance, "vkDestroyDevice");
        if (dd) dd(ctx->device, NULL);
    }
    if (ctx->instance && ctx->gipa) {
        PFN_vkDestroyInstance di = (PFN_vkDestroyInstance)ctx->gipa(ctx->instance, "vkDestroyInstance");
        if (di) di(ctx->instance, NULL);
    }
    if (ctx->dl) dlclose(ctx->dl);
    pthread_mutex_destroy(&ctx->queue_mutex);
    free(ctx);
}
