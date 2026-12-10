#ifndef INCLUDE_LIGHTING_LPV_DIRECTIONAL
#define INCLUDE_LIGHTING_LPV_DIRECTIONAL

#include "voxelization.glsl"

const int lpv_source_radius = 15;
const int lpv_source_stride = 2 * lpv_source_radius + 1;
const int lpv_source_stride_squared = lpv_source_stride * lpv_source_stride;
const float lpv_source_radius_squared = float(lpv_source_radius * lpv_source_radius);

// Store a relative emitter offset in the unused RGBA16F alpha channel. The
// codes use only finite, positive, normal binary16 values. Zero means no source.
float pack_lpv_source(ivec3 offset) {
    ivec3 cell = offset + lpv_source_radius;
    uint code = uint(cell.x + cell.y * lpv_source_stride
        + cell.z * lpv_source_stride_squared);
    // Shift the half mantissa into binary32 and add the exponent bias difference.
    return uintBitsToFloat(((code + 1024u) << 13u) + 0x38000000u);
}

ivec3 unpack_lpv_source(float packed_source) {
    int code = int((floatBitsToUint(packed_source) - 0x38000000u) >> 13u) - 1024;
    return ivec3(code % lpv_source_stride,
                 (code / lpv_source_stride) % lpv_source_stride,
                 code / lpv_source_stride_squared) - lpv_source_radius;
}

bool lpv_source_in_bounds(ivec3 cell) {
    return all(greaterThanEqual(cell, ivec3(0))) && all(lessThan(cell, voxel_volume_size));
}

#ifndef PROGRAM_SHADOWCOMP
uniform usampler3D voxel_sampler;

float read_lpv_source(ivec3 cell) {
    if ((frameCounter & 1) == 0) {
        return texelFetch(light_sampler_a, cell, 0).a;
    }
    return texelFetch(light_sampler_b, cell, 0).a;
}

// Grid traversal visits each crossed voxel, including short intersections
// near the edges of blocks. An exact tie steps across every coincident plane.
bool trace_lpv_source(vec3 origin, vec3 direction, ivec3 cell, ivec3 source_cell) {
    ivec3 cell_step = ivec3(sign(direction));
    vec3 stride = 1.0 / max(abs(direction), vec3(eps));
    vec3 first_plane = mix(vec3(cell), vec3(cell + 1), greaterThan(cell_step, ivec3(0)));
    vec3 next_plane = abs(first_plane - origin) * stride;
    next_plane = mix(next_plane, vec3(1e6), equal(cell_step, ivec3(0)));

    // At most sqrt(3) * 15 cell crossings for a ray of length <= 15.
    for (int i = 0; i < 30; ++i) {
        if (cell == source_cell) {
            return true;
        }
        uint block_id = texelFetch(voxel_sampler, cell, 0).x;
        if (block_id != 0u && block_id < 128u && !is_lpv_translucent(block_id)) {
            return false;
        }
        bvec3 crossed = lessThanEqual(next_plane, vec3(min_of(next_plane)));
        cell += cell_step * ivec3(crossed);
        next_plane += mix(vec3(0.0), stride, crossed);
    }
    return false;
}

float get_lpv_direct_weight(vec3 voxel_pos, vec3 normal) {
    ivec3 cell = ivec3(floor(voxel_pos));
    if (!lpv_source_in_bounds(cell)) {
        return 0.0;
    }
    float packed_source = read_lpv_source(cell);
    if (packed_source <= 0.0) {
        return 0.0;
    }

    ivec3 source_cell = cell + unpack_lpv_source(packed_source);
    if (!lpv_source_in_bounds(source_cell)) {
        return 0.0;
    }
    uint source_id = texelFetch(voxel_sampler, source_cell, 0).x & 127u;
    if (!is_lpv_emitter(source_id)) {
        return 0.0;
    }

    vec3 to_source = (vec3(source_cell) + 0.5) - voxel_pos;
    float distance_to_source = length(to_source);
    if (distance_to_source >= float(ML_DIRECT_BLOCK_RANGE)) {
        return 0.0;
    }
    if (cell == source_cell) {
        return 1.0;
    }

    vec3 direction = to_source / max(distance_to_source, eps);
    float facing = dot(normal, normal) > eps ? sqrt(clamp01(dot(normal, direction))) : 1.0;
    if (facing <= eps || !trace_lpv_source(voxel_pos, direction, cell, source_cell)) {
        return 0.0;
    }
    float range_fade = 1.0 - smoothstep(
        0.8 * float(ML_DIRECT_BLOCK_RANGE), float(ML_DIRECT_BLOCK_RANGE), distance_to_source
    );
    return facing * range_fade;
}
#endif

#endif
