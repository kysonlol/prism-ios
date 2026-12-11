#pragma once

#include "../offsets/offsets.h"

#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <mach/vm_map.h>

#include <cstddef>
#include <cstring>
#include <initializer_list>
#include <limits>
#include <memory>
#include <string>
#include <type_traits>
#include <vector>

namespace memory {

    using Address = std::uintptr_t;

    namespace detail {
        inline bool rangeFits(Address address, std::size_t size) noexcept {
            return address != 0 && size != 0 &&
                size - 1 <= std::numeric_limits<Address>::max() - address;
        }
    }

    [[nodiscard]] inline Address addOffset(Address base, Address offset) noexcept {
        if (base == 0 || offset > std::numeric_limits<Address>::max() - base) {
            return 0;
        }
        return base + offset;
    }

    [[nodiscard]] inline Address moduleBase() noexcept {
        const std::uint32_t count = _dyld_image_count();
        for (std::uint32_t index = 0; index < count; ++index) {
            const char* path = _dyld_get_image_name(index);
            if (path == nullptr) {
                continue;
            }

            const char* name = std::strrchr(path, '/');
            name = name == nullptr ? path : name + 1;
            if (std::strcmp(name, "RobloxLib") == 0 ||
                std::strcmp(name, "RobloxLib.dylib") == 0) {
                return reinterpret_cast<Address>(_dyld_get_image_header(index));
            }
        }
        return 0;
    }

    [[nodiscard]] inline bool readBytes(Address address, void* buffer, std::size_t size) noexcept {
        if (!detail::rangeFits(address, size) ||
            !detail::rangeFits(reinterpret_cast<Address>(buffer), size)) {
            return false;
        }

        vm_size_t copied = 0;
        const kern_return_t result = vm_read_overwrite(
            mach_task_self(),
            static_cast<vm_address_t>(address),
            static_cast<vm_size_t>(size),
            reinterpret_cast<vm_address_t>(buffer),
            &copied
        );
        return result == KERN_SUCCESS && copied == size;
    }

    [[nodiscard]] inline bool writeBytes(Address address, const void* buffer, std::size_t size) noexcept {
        if (!detail::rangeFits(address, size) ||
            !detail::rangeFits(reinterpret_cast<Address>(buffer), size) ||
            size > std::numeric_limits<mach_msg_type_number_t>::max()) {
            return false;
        }

        return vm_write(
            mach_task_self(),
            static_cast<vm_address_t>(address),
            reinterpret_cast<vm_offset_t>(buffer),
            static_cast<mach_msg_type_number_t>(size)
        ) == KERN_SUCCESS;
    }

    template <typename T>
    [[nodiscard]] bool read(Address address, T& value) noexcept {
        static_assert(std::is_trivially_copyable<T>::value, "Memory reads require trivially copyable values");
        static_assert(!std::is_pointer<T>::value, "Use readBytes for buffers and Address for stored pointers");

        if constexpr (std::is_same<T, bool>::value) {
            std::uint8_t byte = 0;
            if (!readBytes(address, &byte, sizeof(byte))) {
                return false;
            }
            value = byte != 0;
        } else {
            unsigned char buffer[sizeof(T)];
            if (!readBytes(address, buffer, sizeof(T))) {
                return false;
            }
            std::memcpy(std::addressof(value), buffer, sizeof(T));
        }
        return true;
    }

    template <typename T>
    [[nodiscard]] bool read(Address base, Address offset, T& value) noexcept {
        return read(addOffset(base, offset), value);
    }

    [[nodiscard]] inline bool readString(Address address, std::string& value,
                                         std::size_t maxLength = 1024) {

        std::uint8_t storage[24] = {};
        if (!read(address, storage)) {
            return false;
        }

        if ((storage[23] & 0x80) == 0) {
            const std::size_t length = storage[23];
            if (length > 22 || length > maxLength) {
                return false;
            }
            value.assign(reinterpret_cast<const char*>(storage), length);
            return true;
        }

        Address data = 0;
        std::uint64_t length = 0;
        std::memcpy(&data, storage, sizeof(data));
        std::memcpy(&length, storage + 8, sizeof(length));
        if (length > maxLength || (length != 0 && data == 0)) {
            return false;
        }
        std::string text(static_cast<std::size_t>(length), '\0');
        if (length != 0 && !readBytes(data, text.data(), text.size())) {
            return false;
        }
        value.swap(text);
        return true;
    }

    template <typename T>
    [[nodiscard]] bool write(Address address, const T& value) noexcept {
        static_assert(std::is_trivially_copyable<T>::value, "Memory writes require trivially copyable values");
        static_assert(!std::is_pointer<T>::value, "Use writeBytes for buffers and Address for stored pointers");

        if constexpr (std::is_same<T, bool>::value) {
            const std::uint8_t byte = value ? 1 : 0;
            return writeBytes(address, &byte, sizeof(byte));
        } else {
            return writeBytes(address, std::addressof(value), sizeof(T));
        }
    }

    template <typename T>
    [[nodiscard]] bool write(Address base, Address offset, const T& value) noexcept {
        return write(addOffset(base, offset), value);
    }

    template <typename Storage>
    [[nodiscard]] bool readFlag(Address base, Address offset, Address mask, bool& value) noexcept {
        static_assert(std::is_integral<Storage>::value && std::is_unsigned<Storage>::value &&
                      !std::is_same<Storage, bool>::value, "Flag storage must be an unsigned integer");

        if (mask == 0 || mask > std::numeric_limits<Storage>::max()) {
            return false;
        }
        Storage bits = 0;
        if (!read(base, offset, bits)) {
            return false;
        }
        const Storage selected = static_cast<Storage>(mask);
        value = (bits & selected) == selected;
        return true;
    }

    template <typename Storage>
    [[nodiscard]] bool writeFlag(Address base, Address offset, Address mask, bool enabled) noexcept {
        static_assert(std::is_integral<Storage>::value && std::is_unsigned<Storage>::value &&
                      !std::is_same<Storage, bool>::value, "Flag storage must be an unsigned integer");

        if (mask == 0 || mask > std::numeric_limits<Storage>::max()) {
            return false;
        }
        Storage bits = 0;
        if (!read(base, offset, bits)) {
            return false;
        }
        const Storage selected = static_cast<Storage>(mask);
        bits = enabled ? static_cast<Storage>(bits | selected) :
            static_cast<Storage>(bits & static_cast<Storage>(~selected));
        return write(base, offset, bits);
    }

    [[nodiscard]] inline Address resolve(Address base, std::initializer_list<Address> chain) noexcept {
        for (Address offset : chain) {
            Address next = 0;
            if (!read(base, offset, next) || next == 0) {
                return 0;
            }
            base = next;
        }
        return base;
    }

    [[nodiscard]] inline Address resolveModule(std::initializer_list<Address> chain) noexcept {
        return resolve(moduleBase(), chain);
    }

    [[nodiscard]] inline bool instanceName(Address instance, std::string& value) {
        const Address container = resolve(instance, {offsets::Instance::NameContainer});
        return readString(addOffset(container, offsets::Instance::Name), value);
    }

    [[nodiscard]] inline bool className(Address instance, std::string& value) {
        return readString(resolve(instance, {offsets::Instance::ClassDescriptor, offsets::Instance::ClassName}), value, 128);
    }

    [[nodiscard]] inline bool isDescendant(Address instance, Address root) noexcept {
        if (root == 0) return false;
        for (std::size_t depth = 0; instance != 0 && depth < 128; ++depth) {
            if (instance == root) return true;
            instance = resolve(instance, {offsets::Instance::Parent});
        }
        return false;
    }

    [[nodiscard]] inline bool children(Address instance, std::vector<Address>& value,
                                       std::size_t maxCount = 4096) {
        Address container = 0;
        if (maxCount == 0 || !read(instance, offsets::Instance::ChildrenStart, container)) {
            return false;
        }
        if (container == 0) {
            value.clear();
            return true;
        }
        Address begin = 0;
        Address end = 0;
        if (!read(container, begin) || !read(container, offsets::Instance::ChildrenEnd, end)) {
            return false;
        }
        if (begin == end) {
            value.clear();
            return true;
        }


        constexpr std::size_t stride = 2 * sizeof(Address);
        if (begin == 0 || end < begin || end - begin > 0x200000 ||
            (end - begin) % stride != 0) {
            return false;
        }
        std::size_t count = (end - begin) / stride;
        if (count > 4096) count = 4096;
        if (count > maxCount) count = maxCount;
        std::vector<Address> entries(count * 2);
        if (!readBytes(begin, entries.data(), count * stride)) {
            return false;
        }
        std::vector<Address> result;
        result.reserve(count);
        for (std::size_t index = 0; index < count; ++index) {
            const Address child = entries[index * 2];
            Address parent = 0;
            if (child != 0 && read(child, offsets::Instance::Parent, parent) && parent == instance) {
                result.push_back(child);
            }
        }
        value.swap(result);
        return true;
    }

    [[nodiscard]] inline Address findChild(Address instance, const char* name) {
        if (name == nullptr) return 0;
        std::vector<Address> instances;
        if (!children(instance, instances)) return 0;
        for (Address child : instances) {
            std::string childName;
            if (instanceName(child, childName) && childName == name) return child;
        }
        return 0;
    }

    template <typename T>
    [[nodiscard]] bool writeChain(Address base, std::initializer_list<Address> chain,
                                  Address offset, const T& value) noexcept {
        return write(resolve(base, chain), offset, value);
    }

    template <typename T>
    [[nodiscard]] bool writeModule(std::initializer_list<Address> chain,
                                   Address offset, const T& value) noexcept {
        return write(resolveModule(chain), offset, value);
    }

    [[nodiscard]] inline Address visualEngine() noexcept {
        return resolveModule({offsets::VisualEngine::Pointer});
    }

    [[nodiscard]] inline Address renderView() noexcept {
        return resolve(visualEngine(), {offsets::VisualEngine::RenderView});
    }

    [[nodiscard]] inline Address fakeDataModel() noexcept {
        return resolve(visualEngine(), {offsets::VisualEngine::FakeDataModel});
    }

    [[nodiscard]] inline Address dataModel() noexcept {
        return resolve(fakeDataModel(), {offsets::FakeDataModel::RealDataModel});
    }

    [[nodiscard]] inline Address workspace() noexcept {
        return resolve(dataModel(), {offsets::DataModel::Workspace});
    }

    [[nodiscard]] inline Address currentCamera() noexcept {
        return resolve(workspace(), {offsets::Workspace::CurrentCamera});
    }

    [[nodiscard]] inline Address world() noexcept {
        return resolve(workspace(), {offsets::Workspace::World});
    }

    [[nodiscard]] inline Address taskScheduler() noexcept {
        return resolveModule({offsets::TaskScheduler::Pointer});
    }

    [[nodiscard]] inline Address sky(Address lighting) noexcept {
        return resolve(lighting, {offsets::Lighting::Sky});
    }

    [[nodiscard]] inline Address atmosphere(Address lighting) noexcept {
        return resolve(lighting, {offsets::Lighting::Atmosphere});
    }

    [[nodiscard]] inline Address localPlayer(Address players) noexcept {
        return resolve(players, {offsets::Players::LocalPlayer});
    }

    [[nodiscard]] inline Address character(Address player) noexcept {
        return resolve(player, {offsets::Player::ModelInstance});
    }

    [[nodiscard]] inline Address team(Address player) noexcept {
        return resolve(player, {offsets::Player::Team});
    }

    [[nodiscard]] inline Address primaryPart(Address model) noexcept {
        return resolve(model, {offsets::Model::PrimaryPart});
    }

    [[nodiscard]] inline Address primitive(Address basePart) noexcept {
        return resolve(basePart, {offsets::BasePart::Primitive});
    }

    [[nodiscard]] inline Address inputObject(Address mouseService) noexcept {
        return resolve(mouseService, {offsets::MouseService::InputObject});
    }

    template <Address (*Root)() noexcept = nullptr>
    class Object {
    public:
        Object() noexcept = default;

        explicit Object(Address base) noexcept : base_(base), resolver_(nullptr) {}

        [[nodiscard]] Address address() const noexcept {
            return resolver_ == nullptr ? base_ : resolver_();
        }

        template <typename T>
        [[nodiscard]] bool read(Address offset, T& value) const noexcept {
            return memory::read(address(), offset, value);
        }

        template <typename T>
        [[nodiscard]] bool write(Address offset, const T& value) const noexcept {
            return memory::write(address(), offset, value);
        }

        [[nodiscard]] Address resolve(std::initializer_list<Address> chain) const noexcept {
            return memory::resolve(address(), chain);
        }

    private:
        Address base_ = 0;
        Address (*resolver_)() noexcept = Root;
    };

    using Atmosphere = Object<>;
    using BasePart = Object<>;
    using BloomEffect = Object<>;
    using Camera = Object<currentCamera>;
    using CharacterMesh = Object<>;
    using DataModel = Object<dataModel>;
    using FakeDataModel = Object<fakeDataModel>;
    using GuiBase2D = Object<>;
    using GuiObject = Object<>;
    using Humanoid = Object<>;
    using InputObject = Object<>;
    using Instance = Object<>;
    using Lighting = Object<>;
    using LightingParameters = Object<>;
    using MaterialColors = Object<>;
    using MeshPart = Object<>;
    using Model = Object<>;
    using MouseService = Object<>;
    using Player = Object<>;
    using Players = Object<>;
    using Primitive = Object<>;
    using ProximityPrompt = Object<>;
    using RenderView = Object<renderView>;
    using Sky = Object<>;
    using TaskScheduler = Object<taskScheduler>;
    using Team = Object<>;
    using Terrain = Object<>;
    using Tool = Object<>;
    using Value = Object<>;
    using VisualEngine = Object<visualEngine>;
    using Workspace = Object<workspace>;
    using World = Object<world>;

    template <typename Storage>
    class PrimitiveFlags {
    public:
        explicit PrimitiveFlags(Address primitive) noexcept : primitive_(primitive) {}

        [[nodiscard]] bool read(Address mask, bool& value) const noexcept {
            return readFlag<Storage>(primitive_, offsets::Primitive::PrimitiveFlags, mask, value);
        }

        [[nodiscard]] bool write(Address mask, bool enabled) const noexcept {
            return writeFlag<Storage>(primitive_, offsets::Primitive::PrimitiveFlags, mask, enabled);
        }

    private:
        Address primitive_;
    };

}
