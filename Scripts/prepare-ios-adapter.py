#!/usr/bin/env python3
"""Generate a iOS Metal transport and memory adapters; upstream remains byte-identical."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/'ThirdParty/SpektraLab/engine/src/gpu/metal_gpu.cpp').read_text()
s='#include <TargetConditionals.h>\n#include <objc/runtime.h>\n'+s
old='        MTL::Texture* tex = b->mtl->newTexture(desc, 0, size_t(row_stride_px) * 8);'
new='''#if TARGET_OS_SIMULATOR
        // Simulator refuses buffer-backed shared textures. Copy only the final
        // UNORM pixels into a standalone texture; no physics node changes.
        MTL::Texture* tex = device_->newTexture(desc);
        if (tex) {
            tex->replaceRegion(MTL::Region(0, 0, width, height), 0,
                               b->mtl->contents(), size_t(row_stride_px) * 8);
            // spk_result.rgba16 still points into the original persistent
            // buffer. Match upstream's texture-owned backing-store lifetime.
            static char backing_key;
            objc_setAssociatedObject((id)tex, &backing_key, (id)b->mtl,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
#else
        MTL::Texture* tex = b->mtl->newTexture(desc, 0, size_t(row_stride_px) * 8);
#endif'''
assert s.count(old)==1,'Upstream changed; review the adapter rather than guessing'
s=s.replace(old,new)
# The padded film gate can cross the 2D texture limit even when the original
# fits. The iOS bridge accepts either Metal resource as the +1 pixel owner.
anchor = '        MTL::TextureDescriptor* desc = MTL::TextureDescriptor::alloc()->init();'
assert s.count(anchor) == 1
s = s.replace(anchor, """#if TARGET_OS_SIMULATOR
        constexpr uint32_t limit = 8192;
#else
        const uint32_t limit = max_texture_dimension_2d();
#endif
        if (width > limit || height > limit) {
            return b->mtl->retain();
        }
""" + anchor)
release = 'static_cast<MTL::Texture*>(texture)->release()'
assert s.count(release) == 2
s = s.replace(release, 'static_cast<MTL::Resource*>(texture)->release()')
# iOS containers have their own writable temporary directory. Use it for
# upstream's file-backed planes instead of falling back to anonymous memory.
s = '#include <os/proc.h>\n#include <sys/mount.h>\n' + s
anchor = '        char buf[PATH_MAX];'
assert s.count(anchor) == 1
s = s.replace(anchor, """#if TARGET_OS_IOS
        if (const char* dir = std::getenv("TMPDIR"); dir && *dir) return dir;
#endif
""" + anchor)
anchor = '        MTL::Buffer* mtl = device_->newBuffer(bytes, MTL::ResourceStorageModeShared);'
assert s.count(anchor) == 2
guard = """#if TARGET_OS_IOS && !TARGET_OS_SIMULATOR
        // Leave room for AVFoundation, Core Image and the final image encoder.
        if (bytes >= (4u << 20) && os_proc_available_memory() < bytes + (192u << 20)) {
            std::string flush_error;
            if (!flush(flush_error)) { error = flush_error; return {}; }
            trim_pool(0);
            if (os_proc_available_memory() < bytes + (192u << 20)) {
                error = "可用内存不足，无法完成此配方的原尺寸冲洗";
                return {};
            }
        }
#endif
"""
s = s.replace(anchor, guard + anchor)
# A 48 MP RGB float plane occupies 558 MiB. Place full-frame scratch
# planes in reclaimable mappings, including operations that require the
# whole frame (film gate, grain and long-range diffusion).
anchor = '        if (bytes >= (16u << 20)) {'
assert s.count(anchor) == 1
s = s.replace(anchor, """#if TARGET_OS_IOS && !TARGET_OS_SIMULATOR
        if (bytes >= (64u << 20)) return alloc_file_backed(bytes, error);
#endif
""" + anchor)
anchor = '        if (ftruncate(fd, static_cast<off_t>(mapped)) != 0) {'
assert s.count(anchor) == 1
s = s.replace(anchor, """#if TARGET_OS_IOS && !TARGET_OS_SIMULATOR
        struct statfs fs;
        if (fstatfs(fd, &fs) == 0 && uint64_t(fs.f_bavail) * fs.f_bsize < mapped) {
            close(fd);
            error = "临时空间不足，无法完成原尺寸冲洗";
            return {};
        }
#endif
""" + anchor)
p=root/'build/AdaptedSources/metal_gpu_ios.cpp';p.parent.mkdir(parents=True,exist_ok=True)
if not p.exists() or p.read_text()!=s:p.write_text(s)
print('Prepared iOS Metal adapter')
