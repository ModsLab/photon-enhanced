/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c4_taa_exposure:
  TAA and auto exposure

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

out vec2 uv;

flat out float exposure;

#if AUTO_EXPOSURE == AUTO_EXPOSURE_HISTOGRAM \
    && DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM && !defined ML_EYE_ADAPTATION_ACTIVE
flat out vec4[HISTOGRAM_BINS / 4] histogram_pdf;
flat out float histogram_selected_bin;
#endif

uniform sampler2D colortex0; // Scene color
uniform sampler2D colortex5; // Scene history

uniform float frameTime;
uniform float screenBrightness;

#ifdef ML_CAMERA_EFFECTS_ACTIVE
uniform ivec2 eyeBrightness;
flat out vec4 modslab_camera;
uniform sampler2D colortex3; // Window highlights and structural surfaces
#endif

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

#include "/include/utility/color.glsl"

#define get_exposure_from_ev_100(ev100) exp2(-(ev100))
#define get_exposure_from_luminance(l) calibration / (l)
#define get_luminance_from_exposure(e) calibration / (e)

const float K = 12.5; // Light-meter calibration constant
const float sensitivity = 100.0; // ISO
const float calibration = exp2(AUTO_EXPOSURE_BIAS) * K / sensitivity / 1.2;

const float min_luminance
    = get_luminance_from_exposure(get_exposure_from_ev_100(AUTO_EXPOSURE_MIN));
const float max_luminance
    = get_luminance_from_exposure(get_exposure_from_ev_100(AUTO_EXPOSURE_MAX));
const float min_log_luminance = log2(min_luminance);
const float max_log_luminance = log2(max_luminance);

#ifdef MANUAL_EXPOSURE_USE_SCREEN_BRIGHTNESS
float manual_exposure_value
    = mix(min_luminance, max_luminance, screenBrightness);
#else
const float manual_exposure_value = MANUAL_EXPOSURE_VALUE;
#endif

float get_bin_from_luminance(float luminance) {
    const float bin_count = HISTOGRAM_BINS;
    const float rcp_log_luminance_range
        = 1.0 / (max_log_luminance - min_log_luminance);
    const float scaled_min_log_luminance
        = min_log_luminance * rcp_log_luminance_range;

    if (luminance <= min_luminance) {
        return 0.0; // Avoid taking log of 0
    }

    float log_luminance = clamp01(
        log2(luminance) * rcp_log_luminance_range - scaled_min_log_luminance
    );

    return min(bin_count * log_luminance, bin_count - 1.0);
}

float get_luminance_from_bin(int bin) {
    const float log_luminance_range = max_log_luminance - min_log_luminance;

    float log_luminance = bin * rcp(float(HISTOGRAM_BINS));

    return exp2(log_luminance * log_luminance_range + min_log_luminance);
}

void build_histogram(out float[HISTOGRAM_BINS] pdf) {
    // Initialize PDF to 0
    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        pdf[i] = 0.0;
    }

    const ivec2 tiles = ivec2(32, 18);
    const vec2 tile_size = rcp(vec2(tiles));

    float lod = ceil(log2(max_of(view_res * tile_size)));

    // Sample into histogram
    for (int y = 0; y < tiles.y; ++y) {
        for (int x = 0; x < tiles.x; ++x) {
            vec2 coord = vec2(x, y) * tile_size + (0.5 * tile_size);

            vec3 rgb
                = textureLod(colortex0, coord * taau_render_scale, lod).rgb;
            float luminance = dot(rgb, luminance_weights_ap1);

            float bin = get_bin_from_luminance(luminance);

            uint bin0 = uint(bin);
            uint bin1 = bin0 + 1;

            float weight1 = fract(bin);
            float weight0 = 1.0 - weight1;

            pdf[bin0] += weight0;
            pdf[bin1] += weight1;
        }
    }

    // Normalize PDF
    float tile_area = tile_size.x * tile_size.y;
    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        pdf[i] *= tile_area;
    }
}

float get_median_luminance(float[HISTOGRAM_BINS] pdf) {
    float cdf = 0.0;

    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        cdf += pdf[i];
        if (cdf > HISTOGRAM_TARGET) {
            return get_luminance_from_bin(i);
        }
    }

    return 0.0; // ??
}

#ifdef ML_CAMERA_EFFECTS_ACTIVE
#include "/include/post_processing/modslab_camera.glsl"

// The room test uses nearby opaque ceilings and walls on both sides.
vec3 meter_camera() {
    const ivec2 tiles = ivec2(12, 8);
    const vec2 tile_size = 1.0 / vec2(tiles);
    float tile_pixels = min_of(view_res * tile_size * taau_render_scale);
    float lod = max0(floor(log2(max(1.0, tile_pixels))) - 1.0);
    float log_luminance = 0.0;
    float window_coverage = 0.0;
    float ceiling_coverage = 0.0;
    vec2 side_walls = vec2(0.0);
    float total_weight = 0.0;

    for (int y = 0; y < tiles.y; ++y) {
        for (int x = 0; x < tiles.x; ++x) {
            vec2 meter_uv = (vec2(x, y) + 0.5) * tile_size;
            vec2 offset = meter_uv * 2.0 - 1.0;
            float weight = mix(1.0, exp2(-4.0 * dot(offset, offset)), ML_EYE_CENTER_WEIGHT);
            vec2 coord = meter_uv * taau_render_scale;
#ifdef ML_EYE_ADAPTATION_ACTIVE
            vec3 color = textureLod(colortex0, coord, lod).rgb;
            float luminance = max(1e-4, dot(color, luminance_weights));
            log_luminance += weight * log2(luminance);
#endif
            vec3 geometry = textureLod(colortex3, coord, lod + 1.0).gba;
#ifdef ML_WINDOW_GLARE_ACTIVE
            window_coverage += weight * geometry.x;
#endif
            ceiling_coverage += geometry.y;
            side_walls[x < tiles.x / 2 ? 0 : 1] += geometry.z;
            total_weight += weight;
        }
    }

    float tile_count = float(tiles.x * tiles.y);
    float ceiling = smoothstep(0.025, 0.11, ceiling_coverage / tile_count);
    float walls = smoothstep(0.035, 0.17, 2.0 * min_of(side_walls) / tile_count);
    return vec3(log_luminance / total_weight, window_coverage / total_weight, ceiling * walls);
}

void update_camera_effects() {
    vec3 meter = meter_camera();
    float sky_light = clamp01(float(eyeBrightness.y) / 240.0);
    float room = meter.z * (1.0 - smoothstep(0.90, 1.0, sky_light));
    modslab_camera = vec4(0.0);

#ifdef ML_EYE_ADAPTATION_ACTIVE
    float base_exposure = get_exposure_from_ev_100(manual_exposure_value);
    float log_luminance = meter.x + log2(base_exposure);
    float threshold = log2(ML_EYE_TARGET_LUMINANCE);
    float dim_scene = 1.0 - smoothstep(threshold - 2.0, threshold, log_luminance);
    float blocklight = float(eyeBrightness.x) / 240.0;
    float artificial_light = smoothstep(0.55, 1.0, blocklight);
    float deep_darkness = camera_enclosure(eyeBrightness.y) *
        (1.0 - smoothstep(0.12, 0.45, sky_light)) * dim_scene;
    float target_darkness = max(room, deep_darkness) *
        mix(dim_scene, 1.0, ML_EYE_ENCLOSURE_WEIGHT) *
        (1.0 - 0.85 * artificial_light);
    float previous_darkness = get_camera_history(colortex5, camera_darkness_texel, target_darkness);
    float half_life = target_darkness < previous_darkness
        ? ML_EYE_LIGHT_HALF_LIFE
        : ML_EYE_DARK_HALF_LIFE;
    float darkness = adapt_camera_value(previous_darkness, target_darkness, half_life, frameTime);
    float exit_threshold = log2(ML_EYE_EXIT_THRESHOLD);
    float bright_scene = smoothstep(exit_threshold - 2.5, exit_threshold, log_luminance);
    float exit_glare = smoothstep(0.0, 0.85, darkness - target_darkness) *
        (1.0 - room) * bright_scene;

    // The light meter can change immediately when a doorway enters the view.
    // Filter the displayed glare separately from the eye's dark adaptation.
    float previous_glare = get_camera_history(colortex5, exit_glare_texel, 0.0);
    float glare_half_life = exit_glare > previous_glare
        ? ML_EYE_GLARE_ATTACK
        : min(0.18, ML_EYE_LIGHT_HALF_LIFE);
    float visible_glare = adapt_camera_value(previous_glare, exit_glare, glare_half_life, frameTime);
    modslab_camera.xy = vec2(darkness, visible_glare);
    exposure = base_exposure * exp2(ML_EYE_MAX_BOOST * darkness);
#endif

#ifdef ML_WINDOW_GLARE_ACTIVE
    float target_window = room > 0.0
        ? smoothstep(0.0, ML_WINDOW_ADAPT_COVERAGE, meter.y)
        : 0.0;
    float previous_window = get_camera_history(colortex5, window_adaptation_texel, 0.0);
    float window_half_life = target_window > previous_window
        ? ML_WINDOW_FADE_TIME
        : ML_WINDOW_RECOVERY_TIME;
    modslab_camera.z = adapt_camera_value(previous_window, target_window, window_half_life, frameTime);
    float window_room = room * (1.0 - smoothstep(0.65, 0.90, meter.y));
    float previous_room = get_camera_history(colortex5, window_room_texel, 0.0);
    modslab_camera.w = adapt_camera_value(previous_room, window_room, 0.12, frameTime);
#endif
}
#endif

void main() {
    uv = gl_MultiTexCoord0.xy;

    // Auto exposure

#ifdef ML_CAMERA_EFFECTS_ACTIVE
    update_camera_effects();
#endif

#if defined ML_EYE_ADAPTATION_ACTIVE
    // update_camera_effects has already set the exposure.
#elif AUTO_EXPOSURE == AUTO_EXPOSURE_OFF
    exposure = get_exposure_from_ev_100(manual_exposure_value);
#else
    float previous_exposure = texelFetch(colortex5, ivec2(0), 0).a;

#if AUTO_EXPOSURE == AUTO_EXPOSURE_SIMPLE
    float lod = ceil(log2(max_of(view_res)));
    vec3 rgb
        = textureLod(colortex0, vec2(0.5 * taau_render_scale), int(lod)).rgb;
    float luminance
        = clamp(dot(rgb, luminance_weights), min_luminance, max_luminance);
#elif AUTO_EXPOSURE == AUTO_EXPOSURE_HISTOGRAM
    float[HISTOGRAM_BINS] pdf;
    build_histogram(pdf);

    float luminance = get_median_luminance(pdf);
#endif

    float target_exposure = get_exposure_from_luminance(luminance);

    if (isnan(previous_exposure) || isinf(previous_exposure)) {
        previous_exposure = target_exposure;
    }

    float adjustment_rate = target_exposure < previous_exposure
        ? AUTO_EXPOSURE_RATE_DIM_TO_BRIGHT
        : AUTO_EXPOSURE_RATE_BRIGHT_TO_DIM;
    float blend_weight = exp(-adjustment_rate * frameTime);

    exposure = mix(target_exposure, previous_exposure, blend_weight);
#endif

#if AUTO_EXPOSURE == AUTO_EXPOSURE_HISTOGRAM \
    && DEBUG_VIEW == DEBUG_VIEW_HISTOGRAM && !defined ML_EYE_ADAPTATION_ACTIVE
    for (int i = 0; i < HISTOGRAM_BINS; ++i) {
        histogram_pdf[i >> 2][i & 3] = pdf[i];
    }
    histogram_selected_bin = get_bin_from_luminance(luminance);
#endif

    gl_Position = vec4(gl_Vertex.xy * 2.0 - 1.0, 0.0, 1.0);
}
