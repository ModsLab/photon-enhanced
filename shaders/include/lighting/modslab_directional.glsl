#ifndef INCLUDE_LIGHTING_MODSLAB_DIRECTIONAL
#define INCLUDE_LIGHTING_MODSLAB_DIRECTIONAL

#if defined WORLD_OVERWORLD && defined ML_DIRECTIONAL_LIGHT
float get_directional_enclosure(float skylight) {
    return 1.0 - smoothstep(0.53, 0.96, skylight);
}
#endif

#endif
