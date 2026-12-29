#if defined(VERTEX) || __VERSION__ > 100 || defined(GL_FRAGMENT_PRECISION_HIGH)
extern highp vec2 image_dims;
#else
extern mediump vec2 image_dims;
#endif
uniform float card_x;
uniform int front;

vec4 effect(vec4 colour, Image atlas, vec2 uv, vec2 screen) {
    vec2 pos = mod(uv * image_dims, 71.0);
    float step_x = card_x / (71.0 * image_dims.x);
    vec4 pixel = Texel(atlas, uv);
    vec4 sample_mid = Texel(atlas, vec2(uv.x - pos.x / image_dims.x + 42.5 * step_x, uv.y));
    bool face = front > 0;
    if (!face) sample_mid.a = 1.0;
    if ((pixel.a <= 0.0 && !face) || pos.x <= 1.0) return vec4(pixel.rgb, 0.0);
    if (pos.x <= 0.24 * card_x - 2.0) {
        vec4 right = Texel(atlas, uv + vec2(52.0 * step_x, 0.0));
        return right.a > 0.0 || face ? right : sample_mid;
    }
    if (pos.x <= 0.3 * card_x) {
        if (face) return vec4(pixel.rgb, 0.0);
        float y = pos.y;
        vec3 rgb = vec3(255.0);
        if ((y > 24.0 && y <= 39.0) || (y > 68.0 && y <= 84.0)) return vec4(sample_mid.rgb, pixel.a);
        if (y > 43.0 && y <= 48.0) rgb = vec3(79,99,103);
        if (y > 48.0 && y <= 53.0) rgb = vec3(122,142,146);
        if (y > 53.0 && y <= 58.0) rgb = vec3(162,180,184);
        if (y > 58.0 && y <= 63.0) rgb = vec3(210,223,225);
        if (y > 63.0 && y <= 68.0) rgb = vec3(236,244,245);
        return vec4(rgb / 255.0, pixel.a);
    }
    if (pos.x <= 0.870 * card_x) {
        vec4 left = Texel(atlas, uv - vec2(20.0 * step_x, 0.0));
        return left.a > 0.0 || face ? left : sample_mid;
    }
    if (pos.x < card_x - 1.0) return sample_mid;
    return vec4(pixel.rgb, 0.0);
}
