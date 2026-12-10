#ifndef INCLUDE_POST_PROCESSING_MODSLAB_CAMERA
#define INCLUDE_POST_PROCESSING_MODSLAB_CAMERA

// Reserved alpha texels in colortex5. The rest store TAA history age.
const ivec2 camera_darkness_texel = ivec2(1, 0);
const ivec2 exit_glare_texel = ivec2(2, 0);
const ivec2 window_adaptation_texel = ivec2(3, 0);
const ivec2 window_room_texel = ivec2(4, 0);

float camera_enclosure(int sky_light) {
    return 1.0 - smoothstep(
        ML_EYE_OPEN_SKY,
        1.0,
        clamp01(float(sky_light) / 240.0)
    );
}

float adapt_camera_value(float previous, float target, float half_life, float dt) {
    float delta = target - previous;
    if (dt <= 0.0) {
        return previous;
    }
    float blend = 1.0 - exp2(-min(dt, 0.25) / half_life);
    // Keep progressing when the step is smaller than the half-float history precision.
    float step_size = min(abs(delta), max(0.0015, abs(delta) * blend));
    return previous + sign(delta) * step_size;
}

float get_camera_history(sampler2D history, ivec2 texel, float initial_value) {
    // Valid camera histories are negative, unlike ordinary TAA pixel ages.
    float stored = texelFetch(history, texel, 0).a;
    return (stored <= -1.0 && stored >= -2.0) ? -stored - 1.0 : initial_value;
}

#endif
