#include "RetroVK.h"

#ifdef HANDHELD_NATIVE_VULKAN

#define VK_NO_PROTOTYPES
#include "vendor/libretro_vulkan.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The frontend only needs Vulkan 1.1 structures. The two portability extensions
 * were standardized after the pinned headers and do not add any structs here. */
static const char portabilityEnumeration[] = "VK_KHR_portability_enumeration";
static const char portabilitySubset[] = "VK_KHR_portability_subset";
static const VkInstanceCreateFlags enumeratePortability = 0x00000001u;

enum { frameSyncCapacity = 16 };

struct RBVK {
    void *library;
    PFN_vkGetInstanceProcAddr instanceProc;
    PFN_vkGetDeviceProcAddr deviceProc;
    VkInstance instance;
    struct retro_vulkan_context device;
    struct retro_hw_render_context_negotiation_interface_vulkan negotiation;
    struct retro_hw_render_interface_vulkan interface;
    bool notifyCoreOnDestroy;
    bool usable;
    pthread_mutex_t queueLock;
    pthread_mutex_t frameLock;

    VkPhysicalDeviceMemoryProperties memory;
    VkCommandPool pool;
    VkCommandBuffer command;
    VkFence fence;
    bool submitted;
    VkBuffer staging;
    VkDeviceMemory stagingMemory;
    unsigned char *mapped;
    size_t capacity;
    bool coherent;

    struct retro_vulkan_image image;
    uint32_t imageFamily;
    VkSemaphore waits[frameSyncCapacity];
    uint32_t waitCount;
    VkCommandBuffer incomingCommands[frameSyncCapacity];
    uint32_t incomingCount;
    VkSemaphore signal;
    bool validImage;
    bool malformedFrame;

    char error[256];
};

#define INSTANCE(vk, name) ((PFN_##name)((vk)->instanceProc((vk)->instance, #name)))
#define DEVICE(vk, name) ((PFN_##name)((vk)->deviceProc((vk)->device.device, #name)))

static bool failed(RBVK *vk, const char *message) {
    snprintf(vk->error, sizeof(vk->error), "%s", message);
    return false;
}

static bool checked(RBVK *vk, VkResult result, const char *operation) {
    if (result == VK_SUCCESS) return true;
    snprintf(vk->error, sizeof(vk->error), "%s failed (Vulkan %d).", operation, (int)result);
    return false;
}

static bool has_extension(const VkExtensionProperties *properties, uint32_t count, const char *extension) {
    for (uint32_t index = 0; index < count; ++index) {
        if (strcmp(properties[index].extensionName, extension) == 0) return true;
    }
    return false;
}

static bool has_name(const char *const *names, uint32_t count, const char *name) {
    for (uint32_t index = 0; index < count; ++index) {
        if (strcmp(names[index], name) == 0) return true;
    }
    return false;
}

static VkInstance create_instance(void *opaque, const VkInstanceCreateInfo *requested) {
    RBVK *vk = opaque;
    PFN_vkEnumerateInstanceExtensionProperties enumerate = INSTANCE(vk, vkEnumerateInstanceExtensionProperties);
    PFN_vkCreateInstance create = INSTANCE(vk, vkCreateInstance);
    if (!enumerate || !create) {
        failed(vk, "MoltenVK could not provide its Vulkan instance functions.");
        return VK_NULL_HANDLE;
    }

    uint32_t availableCount = 0;
    if (!checked(vk, enumerate(NULL, &availableCount, NULL), "Listing Vulkan instance extensions")) return VK_NULL_HANDLE;
    VkExtensionProperties *available = calloc(availableCount ? availableCount : 1, sizeof(*available));
    if (!available) {
        failed(vk, "Could not allocate Vulkan extension data.");
        return VK_NULL_HANDLE;
    }
    if (!checked(vk, enumerate(NULL, &availableCount, available), "Reading Vulkan instance extensions")) {
        free(available);
        return VK_NULL_HANDLE;
    }

    const char *optional[] = {portabilityEnumeration, VK_KHR_SURFACE_EXTENSION_NAME,
                              VK_KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME};
    const char **extensions = calloc((size_t)requested->enabledExtensionCount + 3, sizeof(*extensions));
    if (!extensions) {
        free(available);
        failed(vk, "Could not allocate Vulkan instance options.");
        return VK_NULL_HANDLE;
    }
    uint32_t count = requested->enabledExtensionCount;
    for (uint32_t index = 0; index < count; ++index) extensions[index] = requested->ppEnabledExtensionNames[index];
    for (unsigned index = 0; index < sizeof(optional) / sizeof(optional[0]); ++index) {
        if (has_extension(available, availableCount, optional[index]) &&
            !has_name(extensions, count, optional[index])) extensions[count++] = optional[index];
    }
    free(available);

    VkApplicationInfo app = requested->pApplicationInfo ? *requested->pApplicationInfo :
        (VkApplicationInfo){.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO};
    if (app.apiVersion < VK_API_VERSION_1_1) app.apiVersion = VK_API_VERSION_1_1;
    VkInstanceCreateInfo options = *requested;
    options.pApplicationInfo = &app;
    options.enabledExtensionCount = count;
    options.ppEnabledExtensionNames = extensions;
    if (has_name(extensions, count, portabilityEnumeration)) options.flags |= enumeratePortability;
    VkInstance instance = VK_NULL_HANDLE;
    const bool success = checked(vk, create(&options, NULL, &instance), "Creating the Vulkan instance");
    free(extensions);
    return success ? instance : VK_NULL_HANDLE;
}

static int device_has_portability_subset(RBVK *vk, VkPhysicalDevice gpu) {
    PFN_vkEnumerateDeviceExtensionProperties enumerate = INSTANCE(vk, vkEnumerateDeviceExtensionProperties);
    uint32_t count = 0;
    if (!checked(vk, enumerate(gpu, NULL, &count, NULL), "Listing Vulkan device extensions")) return -1;
    VkExtensionProperties *properties = calloc(count ? count : 1, sizeof(*properties));
    if (!properties) {
        failed(vk, "Could not allocate Vulkan device extensions.");
        return -1;
    }
    bool success = checked(vk, enumerate(gpu, NULL, &count, properties), "Reading Vulkan device extensions");
    int supported = success ? has_extension(properties, count, portabilitySubset) : -1;
    free(properties);
    return supported;
}

static VkDevice create_device(VkPhysicalDevice gpu, void *opaque, const VkDeviceCreateInfo *requested) {
    RBVK *vk = opaque;
    VkDeviceCreateInfo options = *requested;
    const int portability = device_has_portability_subset(vk, gpu);
    if (portability < 0) return VK_NULL_HANDLE;
    const char **extensions = NULL;
    if (portability && !has_name(options.ppEnabledExtensionNames, options.enabledExtensionCount, portabilitySubset)) {
        const uint32_t count = options.enabledExtensionCount;
        extensions = calloc((size_t)count + 1, sizeof(*extensions));
        if (!extensions) {
            failed(vk, "Could not allocate Vulkan device options.");
            return VK_NULL_HANDLE;
        }
        for (uint32_t index = 0; index < count; ++index) extensions[index] = options.ppEnabledExtensionNames[index];
        extensions[count] = portabilitySubset;
        options.enabledExtensionCount += 1;
        options.ppEnabledExtensionNames = extensions;
    }
    VkDevice device = VK_NULL_HANDLE;
    const bool success = checked(vk, INSTANCE(vk, vkCreateDevice)(gpu, &options, NULL, &device),
                                 "Creating the Vulkan device");
    free(extensions);
    return success ? device : VK_NULL_HANDLE;
}

static bool default_device(RBVK *vk, VkPhysicalDevice gpu) {
    PFN_vkGetPhysicalDeviceQueueFamilyProperties families = INSTANCE(vk, vkGetPhysicalDeviceQueueFamilyProperties);
    uint32_t count = 0;
    families(gpu, &count, NULL);
    VkQueueFamilyProperties *properties = calloc(count ? count : 1, sizeof(*properties));
    if (!properties) return failed(vk, "Could not allocate Vulkan queue information.");
    families(gpu, &count, properties);
    const VkQueueFlags required = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT;
    uint32_t index = 0;
    while (index < count && ((properties[index].queueFlags & required) != required || !properties[index].queueCount)) ++index;
    free(properties);
    if (index == count) return failed(vk, "The Vulkan GPU lacks a shared graphics and compute queue.");

    float priority = 1.0f;
    VkDeviceQueueCreateInfo queue = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = index, .queueCount = 1, .pQueuePriorities = &priority};
    VkDeviceCreateInfo options = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue};
    VkDevice device = create_device(gpu, vk, &options);
    if (!device) return false;
    vk->device = (struct retro_vulkan_context){.gpu = gpu, .device = device, .queue_family_index = index,
        .presentation_queue_family_index = index};
    vk->deviceProc = INSTANCE(vk, vkGetDeviceProcAddr);
    DEVICE(vk, vkGetDeviceQueue)(device, index, 0, &vk->device.queue);
    vk->device.presentation_queue = vk->device.queue;
    return true;
}

static void set_image(void *handle, const struct retro_vulkan_image *image,
                      uint32_t count, const VkSemaphore *semaphores, uint32_t family) {
    RBVK *vk = handle;
    pthread_mutex_lock(&vk->frameLock);
    vk->validImage = image && image->create_info.image;
    vk->malformedFrame |= count > frameSyncCapacity || (count && !semaphores);
    if (vk->validImage) {
        vk->image = *image;
        vk->imageFamily = family;
    }
    vk->waitCount = vk->malformedFrame ? 0 : count;
    if (vk->waitCount) memcpy(vk->waits, semaphores, count * sizeof(*semaphores));
    pthread_mutex_unlock(&vk->frameLock);
}

static uint32_t get_sync_index(void *handle) { (void)handle; return 0; }
static uint32_t get_sync_index_mask(void *handle) { (void)handle; return 1; }

static void set_command_buffers(void *handle, uint32_t count, const VkCommandBuffer *commands) {
    RBVK *vk = handle;
    pthread_mutex_lock(&vk->frameLock);
    vk->malformedFrame |= count > frameSyncCapacity || (count && !commands);
    vk->incomingCount = vk->malformedFrame ? 0 : count;
    if (vk->incomingCount) memcpy(vk->incomingCommands, commands, count * sizeof(*commands));
    pthread_mutex_unlock(&vk->frameLock);
}

static bool finish_copy(RBVK *vk) {
    if (!vk->submitted) return true;
    if (!checked(vk, DEVICE(vk, vkWaitForFences)(vk->device.device, 1, &vk->fence, VK_TRUE, UINT64_MAX),
                 "Waiting for the Vulkan frame")) return false;
    vk->submitted = false;
    return true;
}

static void wait_sync_index(void *handle) {
    RBVK *vk = handle;
    pthread_mutex_lock(&vk->frameLock);
    (void)finish_copy(vk);
    pthread_mutex_unlock(&vk->frameLock);
}

static void lock_queue(void *handle) {
    RBVK *vk = handle;
    pthread_mutex_lock(&vk->queueLock);
}

static void unlock_queue(void *handle) {
    RBVK *vk = handle;
    pthread_mutex_unlock(&vk->queueLock);
}

static void set_signal_semaphore(void *handle, VkSemaphore semaphore) {
    RBVK *vk = handle;
    pthread_mutex_lock(&vk->frameLock);
    vk->signal = semaphore;
    pthread_mutex_unlock(&vk->frameLock);
}

RBVK *rb_vk_create(const char *libraryPath, char *error, size_t capacity) {
    if (!libraryPath || !*libraryPath) {
        if (error && capacity) snprintf(error, capacity, "The MoltenVK library path is missing.");
        return NULL;
    }
    RBVK *vk = calloc(1, sizeof(*vk));
    if (!vk) {
        if (error && capacity) snprintf(error, capacity, "Could not allocate the Vulkan frontend.");
        return NULL;
    }
    vk->library = dlopen(libraryPath, RTLD_NOW | RTLD_LOCAL);
    if (vk->library) vk->instanceProc = (PFN_vkGetInstanceProcAddr)dlsym(vk->library, "vkGetInstanceProcAddr");
    if (!vk->instanceProc) {
        const char *detail = dlerror();
        if (error && capacity) snprintf(error, capacity, "Could not load MoltenVK: %s", detail ? detail : "missing entry point");
        if (vk->library) dlclose(vk->library);
        free(vk);
        return NULL;
    }
    int result = pthread_mutex_init(&vk->queueLock, NULL);
    if (!result) {
        result = pthread_mutex_init(&vk->frameLock, NULL);
        if (result) pthread_mutex_destroy(&vk->queueLock);
    }
    if (result) {
        if (error && capacity) snprintf(error, capacity, "Could not create Vulkan frontend locks.");
        dlclose(vk->library);
        free(vk);
        return NULL;
    }
    return vk;
}

bool rb_vk_negotiate(RBVK *vk, const struct retro_hw_render_context_negotiation_interface *base) {
    if (!vk || !base || vk->instance ||
        base->interface_type != RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN ||
        base->interface_version == 0 || base->interface_version > RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN_VERSION) {
        return false;
    }
    const struct retro_hw_render_context_negotiation_interface_vulkan *details = (const void *)base;
    const size_t size = base->interface_version == 1
        ? offsetof(struct retro_hw_render_context_negotiation_interface_vulkan, create_instance) : sizeof(*details);
    memset(&vk->negotiation, 0, sizeof(vk->negotiation));
    memcpy(&vk->negotiation, details, size);
    return true;
}

bool rb_vk_initialize(RBVK *vk) {
    if (!vk) return false;
    if (vk->instance) return vk->usable;
    const VkApplicationInfo *app = vk->negotiation.get_application_info ? vk->negotiation.get_application_info() : NULL;
    const VkApplicationInfo defaultApp = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "Handheld Studio", .apiVersion = VK_API_VERSION_1_1};
    if (!app) app = &defaultApp;
    if (vk->negotiation.create_instance) {
        vk->instance = vk->negotiation.create_instance(vk->instanceProc, app, create_instance, vk);
        vk->notifyCoreOnDestroy = vk->instance != VK_NULL_HANDLE;
    } else {
        const VkInstanceCreateInfo options = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = app};
        vk->instance = create_instance(vk, &options);
    }
    if (!vk->instance) {
        if (!vk->error[0]) failed(vk, "The core could not negotiate a Vulkan instance.");
        return false;
    }

    PFN_vkEnumeratePhysicalDevices enumerate = INSTANCE(vk, vkEnumeratePhysicalDevices);
    uint32_t count = 0;
    if (!checked(vk, enumerate(vk->instance, &count, NULL), "Listing Vulkan GPUs")) return false;
    if (!count) return failed(vk, "MoltenVK did not expose a Vulkan GPU.");
    VkPhysicalDevice gpu = VK_NULL_HANDLE;
    count = 1;
    VkResult result = enumerate(vk->instance, &count, &gpu);
    if (result != VK_SUCCESS && result != VK_INCOMPLETE) return checked(vk, result, "Selecting the Vulkan GPU");
    if (!gpu) return failed(vk, "No Vulkan GPU could be selected.");

    bool created = false;
    if (vk->negotiation.create_device2) {
        created = vk->negotiation.create_device2(&vk->device, vk->instance, gpu, VK_NULL_HANDLE,
                                                  vk->instanceProc, create_device, vk);
        if (!created) created = vk->negotiation.create_device2(&vk->device, vk->instance, VK_NULL_HANDLE,
                                                               VK_NULL_HANDLE, vk->instanceProc, create_device, vk);
    } else if (vk->negotiation.create_device) {
        const int portability = device_has_portability_subset(vk, gpu);
        if (portability < 0) return false;
        const char *extension = portabilitySubset;
        created = vk->negotiation.create_device(&vk->device, vk->instance, gpu, VK_NULL_HANDLE,
                                                 vk->instanceProc, portability ? &extension : NULL, (unsigned)portability,
                                                 NULL, 0, NULL);
    }
    if (created) vk->notifyCoreOnDestroy = true;
    else if (!default_device(vk, gpu)) return false;
    vk->deviceProc = INSTANCE(vk, vkGetDeviceProcAddr);
    if (!vk->deviceProc || !vk->device.device || !vk->device.gpu || !vk->device.queue) {
        return failed(vk, "The core returned an incomplete Vulkan device.");
    }

    INSTANCE(vk, vkGetPhysicalDeviceMemoryProperties)(vk->device.gpu, &vk->memory);
    const VkCommandPoolCreateInfo pool = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex = vk->device.queue_family_index};
    if (!checked(vk, DEVICE(vk, vkCreateCommandPool)(vk->device.device, &pool, NULL, &vk->pool),
                 "Creating Vulkan frame commands")) return false;
    const VkCommandBufferAllocateInfo command = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = vk->pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1};
    if (!checked(vk, DEVICE(vk, vkAllocateCommandBuffers)(vk->device.device, &command, &vk->command),
                 "Allocating a Vulkan frame command")) return false;
    const VkFenceCreateInfo fence = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    if (!checked(vk, DEVICE(vk, vkCreateFence)(vk->device.device, &fence, NULL, &vk->fence),
                 "Creating the Vulkan frame fence")) return false;
    vk->interface = (struct retro_hw_render_interface_vulkan){
        .interface_type = RETRO_HW_RENDER_INTERFACE_VULKAN,
        .interface_version = RETRO_HW_RENDER_INTERFACE_VULKAN_VERSION,
        .handle = vk, .instance = vk->instance, .gpu = vk->device.gpu, .device = vk->device.device,
        .get_device_proc_addr = vk->deviceProc, .get_instance_proc_addr = vk->instanceProc,
        .queue = vk->device.queue, .queue_index = vk->device.queue_family_index,
        .set_image = set_image, .get_sync_index = get_sync_index, .get_sync_index_mask = get_sync_index_mask,
        .set_command_buffers = set_command_buffers, .wait_sync_index = wait_sync_index,
        .lock_queue = lock_queue, .unlock_queue = unlock_queue, .set_signal_semaphore = set_signal_semaphore
    };
    vk->usable = true;
    vk->error[0] = 0;
    return true;
}

const struct retro_hw_render_interface *rb_vk_interface(RBVK *vk) {
    return vk && vk->usable ? (const void *)&vk->interface : NULL;
}

retro_proc_address_t rb_vk_proc_address(RBVK *vk, const char *symbol) {
    if (!vk || !symbol) return NULL;
    return (retro_proc_address_t)dlsym(vk->library, symbol);
}

const char *rb_vk_error(const RBVK *vk) {
    return vk && vk->error[0] ? vk->error : NULL;
}

static void release_staging(RBVK *vk) {
    VkDevice device = vk->device.device;
    if (vk->mapped) DEVICE(vk, vkUnmapMemory)(device, vk->stagingMemory);
    if (vk->staging) DEVICE(vk, vkDestroyBuffer)(device, vk->staging, NULL);
    if (vk->stagingMemory) DEVICE(vk, vkFreeMemory)(device, vk->stagingMemory, NULL);
    vk->mapped = NULL;
    vk->staging = VK_NULL_HANDLE;
    vk->stagingMemory = VK_NULL_HANDLE;
    vk->capacity = 0;
}

static bool prepare_staging(RBVK *vk, size_t size) {
    if (size <= vk->capacity) return true;
    release_staging(vk);
    VkDevice device = vk->device.device;
    const VkBufferCreateInfo buffer = {.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT};
    if (!checked(vk, DEVICE(vk, vkCreateBuffer)(device, &buffer, NULL, &vk->staging),
                 "Creating the Vulkan readback buffer")) return false;
    VkMemoryRequirements requirements;
    DEVICE(vk, vkGetBufferMemoryRequirements)(device, vk->staging, &requirements);
    uint32_t mappedType = UINT32_MAX;
    vk->coherent = false;
    for (uint32_t index = 0; index < vk->memory.memoryTypeCount; ++index) {
        if (!(requirements.memoryTypeBits & (1u << index))) continue;
        const VkMemoryPropertyFlags flags = vk->memory.memoryTypes[index].propertyFlags;
        if (!(flags & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)) continue;
        mappedType = index;
        if (!(flags & VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) continue;
        vk->coherent = true;
        break;
    }
    if (mappedType == UINT32_MAX) return failed(vk, "MoltenVK did not offer host-visible readback memory.");
    const VkMemoryAllocateInfo allocation = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = requirements.size, .memoryTypeIndex = mappedType};
    void *map = NULL;
    bool success =
        checked(vk, DEVICE(vk, vkAllocateMemory)(device, &allocation, NULL, &vk->stagingMemory),
                "Allocating the Vulkan readback buffer") &&
        checked(vk, DEVICE(vk, vkBindBufferMemory)(device, vk->staging, vk->stagingMemory, 0),
                "Binding the Vulkan readback buffer") &&
        checked(vk, DEVICE(vk, vkMapMemory)(device, vk->stagingMemory, 0, VK_WHOLE_SIZE, 0, &map),
                "Mapping the Vulkan readback buffer");
    if (!success) return false;
    vk->mapped = map;
    vk->capacity = size;
    return true;
}

static bool copy_frame(RBVK *vk, unsigned width, unsigned height, bool bottomLeftOrigin, uint8_t *rgba) {
    if (!vk->validImage || vk->malformedFrame) return failed(vk, "The core did not publish a valid Vulkan frame.");
    const struct retro_vulkan_image image = vk->image;
    const VkImageLayout layout = image.image_layout;
    if (layout != VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL && layout != VK_IMAGE_LAYOUT_GENERAL &&
        layout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) return failed(vk, "Unsupported Vulkan frame layout.");
    const VkFormat format = image.create_info.format;
    const bool bgra = format == VK_FORMAT_B8G8R8A8_UNORM || format == VK_FORMAT_B8G8R8A8_SRGB;
    if (!bgra && format != VK_FORMAT_R8G8B8A8_UNORM && format != VK_FORMAT_R8G8B8A8_SRGB) {
        return failed(vk, "Unsupported Vulkan frame pixel format.");
    }
    uint32_t sourceFamily = vk->imageFamily;
    uint32_t destinationFamily = vk->device.queue_family_index;
    if (sourceFamily == VK_QUEUE_FAMILY_IGNORED || sourceFamily == destinationFamily) {
        sourceFamily = destinationFamily = VK_QUEUE_FAMILY_IGNORED;
    } else if (!vk->waitCount || vk->incomingCount) {
        return failed(vk, "Missing Vulkan frame ownership synchronization.");
    }

    const size_t stride = (size_t)width * 4;
    const size_t length = stride * height;
    if (!finish_copy(vk) || !prepare_staging(vk, length)) return false;
    VkDevice device = vk->device.device;
    VkCommandBuffer command = vk->command;
    const VkCommandBufferBeginInfo begin = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    if (!checked(vk, DEVICE(vk, vkResetCommandBuffer)(command, 0), "Resetting a Vulkan frame command") ||
        !checked(vk, DEVICE(vk, vkBeginCommandBuffer)(command, &begin), "Starting a Vulkan frame command")) return false;

    const VkImageSubresourceRange range = {.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
        .baseMipLevel = image.create_info.subresourceRange.baseMipLevel, .levelCount = 1,
        .baseArrayLayer = image.create_info.subresourceRange.baseArrayLayer, .layerCount = 1};
    const VkImageLayout transferLayout = layout == VK_IMAGE_LAYOUT_GENERAL ? layout : VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    const bool transferred = sourceFamily != VK_QUEUE_FAMILY_IGNORED;
    VkImageMemoryBarrier barrier = {.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT, .oldLayout = layout, .newLayout = transferLayout,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = image.create_info.image, .subresourceRange = range};
    PFN_vkCmdPipelineBarrier pipeline_barrier = DEVICE(vk, vkCmdPipelineBarrier);
    if (transferred) {
        VkImageMemoryBarrier acquire = barrier;
        acquire.srcAccessMask = 0;
        acquire.newLayout = layout;
        acquire.srcQueueFamilyIndex = sourceFamily;
        acquire.dstQueueFamilyIndex = destinationFamily;
        pipeline_barrier(command, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                         0, 0, NULL, 0, NULL, 1, &acquire);
    }
    pipeline_barrier(command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                     0, 0, NULL, 0, NULL, 1, &barrier);
    const VkBufferImageCopy region = {.imageSubresource = {.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
        .mipLevel = range.baseMipLevel, .baseArrayLayer = range.baseArrayLayer, .layerCount = 1},
        .imageExtent = {width, height, 1}};
    DEVICE(vk, vkCmdCopyImageToBuffer)(command, barrier.image, transferLayout, vk->staging, 1, &region);
    barrier.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
    barrier.dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
    barrier.oldLayout = transferLayout;
    barrier.newLayout = layout;
    const VkBufferMemoryBarrier toHost = {.sType = VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT, .dstAccessMask = VK_ACCESS_HOST_READ_BIT,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .buffer = vk->staging, .offset = 0, .size = VK_WHOLE_SIZE};
    pipeline_barrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT,
                     VK_PIPELINE_STAGE_ALL_COMMANDS_BIT | VK_PIPELINE_STAGE_HOST_BIT,
                     0, 0, NULL, 1, &toHost, 1, &barrier);
    if (transferred) {
        VkImageMemoryBarrier release = barrier;
        release.oldLayout = layout;
        release.srcAccessMask = VK_ACCESS_MEMORY_READ_BIT;
        release.dstAccessMask = 0;
        release.srcQueueFamilyIndex = destinationFamily;
        release.dstQueueFamilyIndex = sourceFamily;
        pipeline_barrier(command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
                         0, 0, NULL, 0, NULL, 1, &release);
    }
    if (!checked(vk, DEVICE(vk, vkEndCommandBuffer)(command), "Ending a Vulkan frame command") ||
        !checked(vk, DEVICE(vk, vkResetFences)(device, 1, &vk->fence), "Resetting the Vulkan frame fence")) return false;

    VkPipelineStageFlags stages[frameSyncCapacity];
    VkCommandBuffer commands[frameSyncCapacity + 1];
    for (uint32_t index = 0; index < vk->waitCount; ++index) stages[index] = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
    for (uint32_t index = 0; index < vk->incomingCount; ++index) commands[index] = vk->incomingCommands[index];
    commands[vk->incomingCount] = command;
    const VkSubmitInfo submission = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .waitSemaphoreCount = vk->incomingCount ? 0 : vk->waitCount, .pWaitSemaphores = vk->waits,
        .pWaitDstStageMask = stages, .commandBufferCount = vk->incomingCount + 1, .pCommandBuffers = commands,
        .signalSemaphoreCount = vk->signal ? 1 : 0, .pSignalSemaphores = &vk->signal};
    lock_queue(vk);
    VkResult result = DEVICE(vk, vkQueueSubmit)(vk->device.queue, 1, &submission, vk->fence);
    unlock_queue(vk);
    if (!checked(vk, result, "Submitting Vulkan readback")) return false;
    vk->submitted = true;
    if (!finish_copy(vk)) return false;

    if (!vk->coherent) {
        const VkMappedMemoryRange rangeToRead = {.sType = VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,
            .memory = vk->stagingMemory, .offset = 0, .size = VK_WHOLE_SIZE};
        if (!checked(vk, DEVICE(vk, vkInvalidateMappedMemoryRanges)(device, 1, &rangeToRead),
                     "Reading mapped Vulkan memory")) return false;
    }
    for (unsigned row = 0; row < height; ++row) {
        const unsigned sourceRow = bottomLeftOrigin ? height - 1 - row : row;
        memcpy(rgba + (size_t)row * stride, vk->mapped + (size_t)sourceRow * stride, stride);
    }
    if (bgra) {
        for (size_t index = 0; index < length; index += 4) {
            uint8_t blue = rgba[index];
            rgba[index] = rgba[index + 2];
            rgba[index + 2] = blue;
        }
    }
    return true;
}

bool rb_vk_read_frame(RBVK *vk, unsigned width, unsigned height, bool bottomLeftOrigin, uint8_t *rgba) {
    if (!vk || !vk->usable || !rgba || !width || !height || width > SIZE_MAX / 4 / height) return false;
    pthread_mutex_lock(&vk->frameLock);
    const bool success = copy_frame(vk, width, height, bottomLeftOrigin, rgba);
    vk->validImage = false;
    vk->malformedFrame = false;
    vk->waitCount = 0;
    vk->incomingCount = 0;
    vk->signal = VK_NULL_HANDLE;
    pthread_mutex_unlock(&vk->frameLock);
    return success;
}

void rb_vk_destroy(RBVK *vk) {
    if (!vk) return;
    VkDevice device = vk->device.device;
    if (device && vk->deviceProc) {
        lock_queue(vk);
        (void)DEVICE(vk, vkDeviceWaitIdle)(device);
        unlock_queue(vk);
        release_staging(vk);
        if (vk->fence) DEVICE(vk, vkDestroyFence)(device, vk->fence, NULL);
        if (vk->pool) DEVICE(vk, vkDestroyCommandPool)(device, vk->pool, NULL);
    }
    if (vk->notifyCoreOnDestroy && vk->negotiation.destroy_device) vk->negotiation.destroy_device();
    if (device && vk->deviceProc) DEVICE(vk, vkDestroyDevice)(device, NULL);
    if (vk->instance) INSTANCE(vk, vkDestroyInstance)(vk->instance, NULL);
    pthread_mutex_destroy(&vk->frameLock);
    pthread_mutex_destroy(&vk->queueLock);
    dlclose(vk->library);
    free(vk);
}

#endif
