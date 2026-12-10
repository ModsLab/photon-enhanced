#if !defined INCLUDE_LIGHTING_LPV_FLOODFILL
#define INCLUDE_LIGHTING_LPV_FLOODFILL

#include "voxelization.glsl"

#if defined ML_DIRECTIONAL_LIGHT && defined ML_DIRECT_BLOCKLIGHT
#include "directional.glsl"
#endif

vec3 get_emitted_light(uint block_id) {
    if (is_lpv_emitter(block_id)) {
        return texelFetch(light_data_sampler, ivec2(int(block_id) - 32, 0), 0)
            .rgb;
    } else {
        return vec3(0.0);
    }
}

vec3 get_tint(uint block_id, bool is_transparent) {
    if (is_lpv_translucent(block_id)) {
        return texelFetch(light_data_sampler, ivec2(int(block_id) - 81, 1), 0)
            .rgb;
    } else {
        return vec3(is_transparent);
    }
}

ivec3 clamp_to_voxel_volume(ivec3 pos) {
    return clamp(pos, ivec3(0), voxel_volume_size - 1);
}

vec3 gather_light(sampler3D light_sampler, ivec3 pos, ivec3 current_pos, out float source) {
    const ivec3[6] face_offsets = ivec3[6](
        ivec3(1, 0, 0),
        ivec3(0, 1, 0),
        ivec3(0, 0, 1),
        ivec3(-1, 0, 0),
        ivec3(0, -1, 0),
        ivec3(0, 0, -1)
    );
    source = 0.0;
    if (clamp_to_voxel_volume(pos) != pos) {
        return vec3(0.0);
    }

    const float center_weight = 1.05;
    vec4 center = texelFetch(light_sampler, pos, 0);
    vec3 total = center.rgb * center_weight;

#if defined ML_DIRECTIONAL_LIGHT && defined ML_DIRECT_BLOCKLIGHT
    float nearest_distance = lpv_source_radius_squared + 1.0;
    ivec3 nearest_offset = ivec3(0);
    if (center.a > 0.0) {
        ivec3 offset = unpack_lpv_source(center.a);
        ivec3 emitter = current_pos + offset;
        if (lpv_source_in_bounds(emitter)
            && is_lpv_emitter(texelFetch(voxel_sampler, emitter, 0).x & 127u)) {
            nearest_offset = offset;
            nearest_distance = dot(vec3(offset), vec3(offset));
        }
    }
#endif

    for (int i = 0; i < 6; ++i) {
        ivec3 neighbor_pos = clamp_to_voxel_volume(pos + face_offsets[i]);
        vec4 neighbor = texelFetch(light_sampler, neighbor_pos, 0);
        total += neighbor.rgb;

#if defined ML_DIRECTIONAL_LIGHT && defined ML_DIRECT_BLOCKLIGHT
        if (neighbor.a > 0.0) {
            ivec3 offset = (neighbor_pos - pos) + unpack_lpv_source(neighbor.a);
            float distance_squared = dot(vec3(offset), vec3(offset));
            ivec3 emitter = current_pos + offset;
            if (distance_squared < nearest_distance && lpv_source_in_bounds(emitter)
                && is_lpv_emitter(texelFetch(voxel_sampler, emitter, 0).x & 127u)) {
                nearest_offset = offset;
                nearest_distance = distance_squared;
            }
        }
#endif
    }

#if defined ML_DIRECTIONAL_LIGHT && defined ML_DIRECT_BLOCKLIGHT
    if (nearest_distance <= lpv_source_radius_squared) {
        source = pack_lpv_source(nearest_offset);
    }
#endif
    return total * rcp(7.0 * center_weight);
}

void update_lpv(writeonly image3D light_img, sampler3D light_sampler) {
    vec3 current_center
        = get_voxel_volume_center(gbufferModelViewInverse[2].xyz);
    vec3 previous_center = get_voxel_volume_center(vec3(
        gbufferPreviousModelView[0].z,
        gbufferPreviousModelView[1].z,
        gbufferPreviousModelView[2].z
    ));

    ivec3 pos = ivec3(gl_GlobalInvocationID);
    ivec3 previous_pos = ivec3(
        vec3(pos) - floor(previousCameraPosition) + floor(cameraPosition)
        - current_center + previous_center
    );

    uint block_id = texelFetch(voxel_sampler, pos, 0).x;
    bool transparent = block_id == 0u || block_id >= 128u;
    block_id = block_id & 127;
    float source;
    vec3 light_avg = gather_light(light_sampler, previous_pos, pos, source);
    vec3 emitted_light = sqr(get_emitted_light(block_id));
    vec3 tint = sqr(get_tint(block_id, transparent));

    vec3 light = emitted_light + light_avg * tint;

#if defined ML_DIRECTIONAL_LIGHT && defined ML_DIRECT_BLOCKLIGHT
    if (is_lpv_emitter(block_id)) {
        source = pack_lpv_source(ivec3(0));
    } else if (!transparent && !is_lpv_translucent(block_id)) {
        source = 0.0;
    }
#endif
    imageStore(light_img, pos, vec4(light, source));
}

#endif // INCLUDE_LIGHTING_LPV_FLOODFILL
