#if !defined INCLUDE_FOG_AIR_FOG_VL
#define INCLUDE_FOG_AIR_FOG_VL

#include "/include/fog/overworld/constants.glsl"
#include "/include/lighting/cloud_shadows.glsl"
#include "/include/lighting/modslab_directional.glsl"
#include "/include/lighting/shadows/distortion.glsl"
#include "/include/misc/lod_mod_support.glsl"
#include "/include/sky/atmosphere.glsl"
#include "/include/utility/encoding.glsl"
#include "/include/utility/phase_functions.glsl"
#include "/include/utility/random.glsl"
#include "/include/utility/space_conversion.glsl"

#if defined SHADOW && !defined PROGRAM_DEFERRED0
bool inside_air_shadow_map(vec3 shadow_pos) {
    return all(greaterThanEqual(shadow_pos, vec3(0.0)))
        && all(lessThan(shadow_pos, vec3(1.0)));
}

vec3 sample_air_shadow(vec3 shadow_pos) {
    // Iris binds shadowtex1 as a depth-comparison sampler.
    vec3 shadow = vec3(textureLod(shadowtex1, shadow_pos, 0.0));
#if defined AIR_FOG_COLORED_LIGHT_SHAFTS && defined SHADOW_COLOR
    if (max_of(shadow) > 0.0) {
        ivec2 texel = ivec2(shadow_pos.xy * vec2(textureSize(shadowtex0, 0)));
        float translucent_depth = texelFetch(shadowtex0, texel, 0).x;
        if (translucent_depth < shadow_pos.z) {
            vec3 tint = clamp01(texelFetch(shadowcolor0, texel, 0).rgb * 4.0);
            if (max_of(tint) > eps) {
                shadow *= tint;
            }
        }
    }
#endif
    return shadow;
}
#endif

#ifdef ML_GODRAYS_ACTIVE
vec3 raymarch_light_shafts(vec3 scene_start, vec3 view_ray, bool sky, float dither) {
    float view_length = length(view_ray);
    float ray_length = sky ? ML_GODRAYS_RANGE : min(view_length, ML_GODRAYS_RANGE);
    float moon_weight = sunAngle < 0.5 ? 1.0 : ML_GODRAYS_MOON;
    float weather_weight = mix(1.0, ML_GODRAYS_RAIN, rainStrength);
    float strength = ML_GODRAYS_INTENSITY * moon_weight * weather_weight
        * clamp01(1.0 - blindness - darknessFactor);
    if (view_length <= eps || strength <= eps || max_of(light_color) <= eps) {
        return vec3(0.0);
    }

    vec3 world_dir = view_ray / view_length;
    vec3 shadow_origin = project_ortho(shadowProjection, transform(shadowModelView, scene_start));
    vec3 shadow_dir = diagonal(shadowProjection).xyz * (mat3(shadowModelView) * world_dir);

    // Keep fine sampling near the camera even when the view ends in distant sky.
    // This pass also works below the altitude range of Photon's atmospheric fog.
    const uint samples = uint(ML_GODRAYS_SAMPLES);
    float segment_start = 0.0;
    vec3 scattering = vec3(0.0);
    for (uint i = 0u; i < samples; ++i) {
        float u = float(i + 1u) / float(samples);
        float segment_end = ray_length * u * (0.25 + 0.75 * u);
        float step_length = segment_end - segment_start;
        float t = segment_start + dither * step_length;
        segment_start = segment_end;

        vec3 shadow_pos = distort_shadow_space(shadow_origin + shadow_dir * t) * 0.5 + 0.5;
        if (!inside_air_shadow_map(shadow_pos)) {
            continue;
        }
        float range_fade = 1.0 - smoothstep(0.60, 1.0, t / ML_GODRAYS_RANGE);
        float shadow_edge_fade = 1.0 - smoothstep(
            0.90, 1.0, max_of(abs(shadow_pos.xy * 2.0 - 1.0))
        );
        float transmittance = exp(-0.02 * t);
        scattering += sample_air_shadow(shadow_pos) * (step_length * transmittance)
            * (range_fade * shadow_edge_fade);
    }

    // Side lighting stays visible in a dark room without giving exposed terrain the same haze.
    float outdoor = smoothstep(0.50, 0.95, eye_skylight);
    float density = mix(0.0065, 0.0012, outdoor);
    float LoV = clamp(dot(world_dir, light_dir), -1.0, 1.0);
    float phase = mix(isotropic_phase, henyey_greenstein_phase(LoV, ML_GODRAYS_FOCUS), 0.55);
    return scattering * light_color * (density * phase * strength);
}
#endif

vec2 air_fog_density(vec3 world_pos) {
    const vec2 mul = -rcp(air_fog_falloff_half_life);
    const vec2 add = -mul * air_fog_falloff_start;

    vec2 density = exp2(min(world_pos.y * mul + add, 0.0));

    // fade away below sea level
    density *= linear_step(air_fog_volume_bottom, SEA_LEVEL, world_pos.y);

#ifdef AIR_FOG_CLOUDY_NOISE
    const vec3 wind = 0.0003 * vec3(1.0, 0.0, 0.7);

    float noise
        = texture(noisetex, 0.001 * world_pos.xz + wind.xz * frameTimeCounter)
              .w;

    density.y *= 4.0 * sqr(noise);
#endif

    return density * (0.5 * OVERWORLD_FOG_INTENSITY);
}

mat2x3 raymarch_air_fog(
    vec3 world_start_pos,
    vec3 world_end_pos,
    bool sky,
    float skylight,
    float dither
) {
    vec3 world_dir = world_end_pos - world_start_pos;
    float ray_length = length(world_dir);
    if (ray_length < eps) {
        return mat2x3(vec3(0.0), vec3(1.0));
    }
    world_dir /= ray_length;

#ifdef LOD_MOD_ACTIVE
    float fog_end = float(lod_render_distance);
#else
    float fog_end = far;
#endif
    float distance_to_volume_start = 0.0;
    float distance_to_volume_end = sky ? fog_end : min(ray_length, fog_end);

    if (abs(world_dir.y) < eps) {
        if (world_start_pos.y < air_fog_volume_bottom || world_start_pos.y > air_fog_volume_top) {
            return mat2x3(vec3(0.0), vec3(1.0));
        }
    } else {
        vec2 plane_distances = (vec2(air_fog_volume_bottom, air_fog_volume_top)
            - world_start_pos.y) / world_dir.y;
        distance_to_volume_start = max(0.0, min(plane_distances.x, plane_distances.y));
        distance_to_volume_end = min(distance_to_volume_end, max(plane_distances.x, plane_distances.y));
    }
    ray_length = distance_to_volume_end - distance_to_volume_start;
    if (ray_length <= 0.0) {
        return mat2x3(vec3(0.0), vec3(1.0));
    }

    vec3 shadow_start_pos = transform(shadowModelView, world_start_pos - cameraPosition);
    shadow_start_pos = project_ortho(shadowProjection, shadow_start_pos);
    vec3 shadow_dir = diagonal(shadowProjection).xyz * (mat3(shadowModelView) * world_dir);

    uint step_count = min(
        uint(float(air_fog_min_step_count) + air_fog_step_count_growth * ray_length),
        air_fog_max_step_count
    );

    float step_length = ray_length * rcp(float(step_count));

    vec3 world_step = world_dir * step_length;
    vec3 world_pos = world_start_pos
        + world_dir * (distance_to_volume_start + step_length * dither);

    vec3 shadow_step = shadow_dir * step_length;
    vec3 shadow_pos = shadow_start_pos
        + shadow_dir * (distance_to_volume_start + step_length * dither);

    vec3 transmittance = vec3(1.0);

    mat2x3 light_sun = mat2x3(0.0); // Rayleigh, mie
    mat2x3 light_sky = mat2x3(0.0); // Rayleigh, mie

    for (uint i = 0u; i < step_count;
         ++i, world_pos += world_step, shadow_pos += shadow_step) {
        vec3 shadow = vec3(1.0);
#if defined SHADOW && !defined PROGRAM_DEFERRED0
        vec3 shadow_screen_pos = distort_shadow_space(shadow_pos) * 0.5 + 0.5;
        if (inside_air_shadow_map(shadow_screen_pos)) {
            shadow = sample_air_shadow(shadow_screen_pos);
        }
#endif

        vec2 density = air_fog_density(world_pos) * step_length;

        vec3 step_optical_depth
            = fog_params.rayleigh_scattering_coeff * density.x
            + fog_params.mie_extinction_coeff * density.y;
        vec3 step_transmittance = exp(-step_optical_depth);
        vec3 step_transmitted_fraction = mix(
            1.0 - 0.5 * step_optical_depth,
            (1.0 - step_transmittance) / max(step_optical_depth, eps),
            greaterThan(step_optical_depth, vec3(1e-4))
        );

        vec3 visible_scattering = step_transmitted_fraction * transmittance;

        light_sun[0] += visible_scattering * density.x * shadow;
        light_sun[1] += visible_scattering * density.y * shadow;
        light_sky[0] += visible_scattering * density.x;
        light_sky[1] += visible_scattering * density.y;

        transmittance *= step_transmittance;
    }

    light_sun[0] *= fog_params.rayleigh_scattering_coeff;
    light_sun[1] *= fog_params.mie_scattering_coeff;
    light_sky[0] *= fog_params.rayleigh_scattering_coeff;
    light_sky[1] *= fog_params.mie_scattering_coeff;

    if (!sky) {
        // Skylight falloff
        light_sky[0] *= max(skylight, eye_skylight);
        light_sky[1] *= max(skylight, eye_skylight);
    }

    float LoV = clamp(dot(world_dir, light_dir), -1.0, 1.0);
    vec3 scattering = vec3(0.0);
    float scatter_decay = 0.5;
#ifdef ML_DIRECTIONAL_LIGHT
    float enclosure = sky ? 0.0 : get_directional_enclosure(max(skylight, eye_skylight));
    light_sky *= mix(1.0, ML_DIRECT_SKY_FILL, enclosure);
    scatter_decay *= mix(1.0, ML_DIRECT_SUN_BOUNCE, enclosure);
#endif

    // Multiple scattering
    float scatter_amount = 1.0;
    float anisotropy = 1.0;

#if defined PROGRAM_DEFERRED0
    vec3 ambient_color = ambient_color_fog;
#endif

    scattering += 2.0 * light_sky * vec2(isotropic_phase) * ambient_color;

    for (int i = 0; i < 4; ++i) {
        float mie_phase = 0.7 * henyey_greenstein_phase(LoV, 0.5 * anisotropy)
            + 0.3 * henyey_greenstein_phase(LoV, -0.2 * anisotropy);

        scattering += scatter_amount
            * (light_sun * vec2(isotropic_phase, mie_phase)) * light_color
            * (1.0 - 0.9 * rainStrength);

        scatter_amount *= scatter_decay;
        anisotropy *= 0.7;
    }
    // Brighten fog at sunrise and sunset.
    float evening_glow
        = 0.75 * linear_step(0.05, 1.0, exp(-300.0 * sqr(sun_dir.y + 0.02)));
    scattering += scattering * evening_glow;
    scattering *= clamp01(1.0 - blindness - darknessFactor);

    return mat2x3(scattering, transmittance);
}

#endif // INCLUDE_FOG_AIR_FOG_VL
