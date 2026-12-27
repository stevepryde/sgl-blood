// SPDX-License-Identifier: MIT OR Apache-2.0
// Lower one specialized Slang entry to HLSL using the same SPIR-V as Vulkan.
#include "shader_bridge.h"
#include <spirv_hlsl.hpp>
#include <spirv_parser.hpp>
#include <algorithm>
#include <cstdio>
#include <stdexcept>
#include <utility>

bool sgl_spv_to_hlsl(const SglSpvResult &spv, const SglD3dRayLayout *layouts, size_t layout_count,
                     std::string &source, bool &uses_builtins, std::vector<uint32_t> *fragment_inputs) {
    using namespace spirv_cross;
    try {
        Parser parser(spv.spv_words, spv.spv_len);
        parser.parse();
        auto &ir = parser.get_parsed_ir();
        // SPIRV-Cross emits varyings in location order before SV_Position.
        // DXC packs each stage independently, so an extra VS output can shift
        // later registers. Keep writes to unused varyings private to the VS.
        if (fragment_inputs) {
            const auto &entry = ir.entry_points.at(ir.default_entry_point);
            for (auto id : entry.interface_variables) {
                if (!ir.has_decoration(id, DecorationLocation)) continue;
                auto &var = ir.get<SPIRVariable>(id);
                uint32_t location = ir.get_decoration(id, DecorationLocation);
                if (entry.model == ExecutionModelFragment && var.storage == StorageClassInput)
                    fragment_inputs->push_back(location);
                if (entry.model == ExecutionModelVertex && var.storage == StorageClassOutput &&
                    std::find(fragment_inputs->begin(), fragment_inputs->end(), location) == fragment_inputs->end()) {
                    var.storage = StorageClassPrivate;
                    // HLSL globals cannot carry interpolation qualifiers.
                    for (auto flag : {DecorationLocation, DecorationComponent, DecorationFlat,
                                      DecorationNoPerspective, DecorationCentroid, DecorationSample})
                        ir.unset_decoration(id, flag);
                }
            }
        }
        // Slang retains the source struct's name even with -obfuscate.
        // DXC already supplies RayDesc for the generated TraceRayInline call.
        ir.for_each_typed_id<SPIRType>([&](ID id, const SPIRType &type) {
            if (type.op == OpTypeStruct && ir.get_name(id) == "RayDesc")
                ir.set_name(id, "SglRayDesc");
        });
        // Slang can share an unsized descriptor type across groups whose root
        // tables have different lengths. Clone each variable's pointer type
        // after iteration, when the IR permits adding IDs.
        SmallVector<std::pair<ID, uint32_t>> arrays;
        ir.for_each_typed_id<SPIRVariable>([&](ID id, const SPIRVariable &var) {
            if (var.storage != StorageClassUniformConstant) return;
            const auto &type = ir.get<SPIRType>(var.basetype);
            if (type.array.size() != 1 || type.array[0] != 0) return;
            uint32_t group = ir.get_decoration(id, DecorationDescriptorSet);
            uint32_t binding = ir.get_decoration(id, DecorationBinding);
            uint32_t count = 0;
            if (group < layout_count) {
                if (binding == 0 && type.basetype == SPIRType::Image) count = layouts[group].maps;
                if (binding == 1 && type.basetype == SPIRType::Sampler) count = layouts[group].samplers;
            }
            if (!count) throw std::runtime_error("missing layout for unbounded descriptor array");
            arrays.emplace_back(id, count);
        });
        uint32_t next_type = ir.increase_bound_by(static_cast<uint32_t>(arrays.size()));
        for (const auto &[id, count] : arrays) {
            auto &var = ir.get<SPIRVariable>(id);
            ir.add_typed_id(TypeType, next_type);
            auto &type = variant_set<SPIRType>(ir.ids[next_type], ir.get<SPIRType>(var.basetype));
            type.array[0] = count;
            var.basetype = next_type++;
        }

        CompilerHLSL compiler(std::move(ir));
        CompilerHLSL::Options options;
        options.shader_model = 66;
        options.support_nonzero_base_vertex_base_instance = true;
        // Default ByteAddressBuffer lowering matches SGL's RAW buffer views.
        compiler.set_hlsl_options(options);
        compiler.set_hlsl_aux_buffer_binding(HLSL_AUX_BINDING_BASE_VERTEX_INSTANCE, 0, SGL_D3D_BUILTIN_SPACE);
        const auto grid = compiler.remap_num_workgroups_builtin();
        if (grid) {
            compiler.set_decoration(grid, DecorationDescriptorSet, SGL_D3D_BUILTIN_SPACE);
            compiler.set_decoration(grid, DecorationBinding, 0);
        }
        source = compiler.compile();
        uses_builtins = grid || compiler.is_hlsl_aux_buffer_binding_used(HLSL_AUX_BINDING_BASE_VERTEX_INSTANCE);
        return true;
    } catch (const std::exception &error) {
        std::fprintf(stderr, "sgl.d3d12 SPIRV-Cross (%s): %s\n", spv.entry_name, error.what());
        return false;
    }
}
