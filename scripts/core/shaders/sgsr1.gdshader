//============================================================================================================
//
//
//                  Copyright (c) 2025, Qualcomm Innovation Center, Inc. All rights reserved.
//                              SPDX-License-Identifier: BSD-3-Clause
//
//============================================================================================================
//
// Copyright (c) 2023, Qualcomm Innovation Center, Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the following conditions are met:
// 1. Redistributions of source code must retain the above copyright notice, this list of conditions and the
//    following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the
//    following disclaimer in the documentation and/or other materials provided with the distribution.
// 3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote
//    products derived from this software without specific prior written permission.
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED
// WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT,
// INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING
// IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
// Port to the Godot shading language of Snapdragon Game Super Resolution v1 (SGSR 1), mobile fragment
// variant (snapdragon-gsr: sgsr/v1/include/glsl/sgsr1_shader_mobile.frag), OperationMode 1 (RGBA, the
// green channel as the edge signal), EdgeThreshold 8/255, EdgeSharpness 2. Licence: converter/THIRD_PARTY.md.
// Changes from the original: Godot has no textureGather, so each gather is four texelFetch reads of the same
// 2x2 footprint in the same order (x = (0,1), y = (1,1), z = (1,0), w = (0,0)); the uniforms are named.
// Perf round 7: a candidate eye-buffer upscaler (FORMATS "Perf round 7"), drawn over a canvas the size of the
// output with `src` the low-resolution frame.
shader_type canvas_item;
render_mode unshaded, blend_disabled;

uniform sampler2D src : filter_linear, repeat_disable;
uniform float edge_threshold = 0.0313725;   // 8 / 255
uniform float edge_sharpness = 2.0;

float fast_lanczos2(float x) {
	float wA = x - 4.0;
	float wB = x * wA - wA;
	wA *= wA;
	return wB * wA;
}

vec2 weight_y(float dx, float dy, float c, float std_) {
	float x = ((dx * dx) + (dy * dy)) * 0.55 + clamp(abs(c) * std_, 0.0, 1.0);
	float w = fast_lanczos2(x);
	return vec2(w, w * c);
}

// textureGather(src, coord, 1) for a coord on a texel corner: the 2x2 texels around it
vec4 gather_g(vec2 coord, vec2 size) {
	ivec2 b = ivec2(floor(coord * size - 0.5));
	ivec2 mx = ivec2(size) - 1;
	return vec4(
		texelFetch(src, clamp(b + ivec2(0, 1), ivec2(0), mx), 0).g,
		texelFetch(src, clamp(b + ivec2(1, 1), ivec2(0), mx), 0).g,
		texelFetch(src, clamp(b + ivec2(1, 0), ivec2(0), mx), 0).g,
		texelFetch(src, clamp(b + ivec2(0, 0), ivec2(0), mx), 0).g);
}

void fragment() {
	vec2 size = vec2(textureSize(src, 0));
	vec2 texel = 1.0 / size;
	vec4 color = vec4(textureLod(src, UV, 0.0).rgb, 0.0);
	vec2 img_coord = UV * size + vec2(-0.5, 0.5);
	vec2 img_px = floor(img_coord);
	vec2 coord = img_px * texel;
	vec2 pl = img_coord - img_px;
	vec4 left = gather_g(coord, size);
	float edge_vote = abs(left.z - left.y) + abs(color.g - left.y) + abs(color.g - left.z);
	if (edge_vote > edge_threshold) {
		coord.x += texel.x;
		vec4 right = gather_g(coord + vec2(texel.x, 0.0), size);
		vec4 up_down;
		up_down.xy = gather_g(coord + vec2(0.0, -texel.y), size).wz;
		up_down.zw = gather_g(coord + vec2(0.0, texel.y), size).yx;
		float mean = (left.y + left.z + right.x + right.w) * 0.25;
		left -= vec4(mean);
		right -= vec4(mean);
		up_down -= vec4(mean);
		color.w = color.g - mean;
		float sum = abs(left.x) + abs(left.y) + abs(left.z) + abs(left.w)
			+ abs(right.x) + abs(right.y) + abs(right.z) + abs(right.w)
			+ abs(up_down.x) + abs(up_down.y) + abs(up_down.z) + abs(up_down.w);
		float std_ = 2.181818 / sum;
		vec2 a = weight_y(pl.x, pl.y + 1.0, up_down.x, std_);
		a += weight_y(pl.x - 1.0, pl.y + 1.0, up_down.y, std_);
		a += weight_y(pl.x - 1.0, pl.y - 2.0, up_down.z, std_);
		a += weight_y(pl.x, pl.y - 2.0, up_down.w, std_);
		a += weight_y(pl.x + 1.0, pl.y - 1.0, left.x, std_);
		a += weight_y(pl.x, pl.y - 1.0, left.y, std_);
		a += weight_y(pl.x, pl.y, left.z, std_);
		a += weight_y(pl.x + 1.0, pl.y, left.w, std_);
		a += weight_y(pl.x - 1.0, pl.y - 1.0, right.x, std_);
		a += weight_y(pl.x - 2.0, pl.y - 1.0, right.y, std_);
		a += weight_y(pl.x - 2.0, pl.y, right.z, std_);
		a += weight_y(pl.x - 1.0, pl.y, right.w, std_);
		float final_y = a.y / a.x;
		float max_y = max(max(left.y, left.z), max(right.x, right.w));
		float min_y = min(min(left.y, left.z), min(right.x, right.w));
		final_y = clamp(edge_sharpness * final_y, min_y, max_y);
		float delta_y = clamp(final_y - color.w, -23.0 / 255.0, 23.0 / 255.0);
		color.rgb = clamp(color.rgb + vec3(delta_y), 0.0, 1.0);
	}
	COLOR = vec4(color.rgb, 1.0);
}
