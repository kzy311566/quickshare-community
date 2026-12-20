package room

import "quickshare/server/internal/rtc"

// 层顺序：高档 → 低档（同时也是 simulcast rid 顺序）。
var layerOrder = []rtc.Layer{rtc.LayerQ, rtc.LayerHD, rtc.LayerSD}

// LayerIndex 返回层的档位序号（越小越高）；未知返回 -1。
func LayerIndex(l rtc.Layer) int {
	switch l {
	case rtc.LayerQ:
		return 0
	case rtc.LayerHD:
		return 1
	case rtc.LayerSD:
		return 2
	}
	return -1
}

func normalizeLayer(l rtc.Layer) rtc.Layer {
	if l == "" || LayerIndex(l) < 0 {
		return rtc.LayerAuto
	}
	return l
}

// ClampLayer 按 maxOriginalLayer（上限）与当前可用层裁剪请求的画质。
//
// 返回实际生效层与原因（user | ceiling | auto）：
//   - requested=auto  → 可用层中最高的一档（受上限约束），reason=auto；
//   - 请求高于上限      → 裁到上限档或上限以下最近的可用层，reason=ceiling；
//   - 请求层不可用      → 落到最近的更低可用层，reason=user。
func ClampLayer(requested, ceiling rtc.Layer, available []rtc.Layer, configured []rtc.LayerSpec) (rtc.Layer, string) {
	requested = normalizeLayer(requested)
	ceiling = normalizeLayer(ceiling)
	if ceiling == rtc.LayerAuto {
		ceiling = rtc.LayerQ
	}
	ceilingIdx := LayerIndex(ceiling)
	if ceilingIdx < 0 {
		ceilingIdx = 0
	}
	avail := effectiveAvailable(available, configured)
	if len(avail) == 0 {
		return ceiling, "ceiling"
	}

	// 允许的候选：可用 且 不高于上限。
	candidates := make([]rtc.Layer, 0, len(avail))
	for _, l := range avail {
		idx := LayerIndex(l)
		if idx < 0 || idx < ceilingIdx {
			continue
		}
		candidates = append(candidates, l)
	}
	if len(candidates) == 0 {
		// 上限比所有可用层都高（例如只推了 sd 而上限是 q）：给最高可用层。
		return avail[0], "ceiling"
	}

	if requested == rtc.LayerAuto {
		return candidates[0], "auto"
	}
	reqIdx := LayerIndex(requested)
	if reqIdx < 0 {
		return candidates[0], "auto"
	}
	if reqIdx < ceilingIdx {
		return candidates[0], "ceiling"
	}
	for _, l := range candidates {
		if LayerIndex(l) >= reqIdx {
			if l == requested {
				return l, "user"
			}
			return l, "user"
		}
	}
	// 所有候选都比请求高：取最低的候选（最接近请求性能）。
	return candidates[len(candidates)-1], "user"
}

// effectiveAvailable 计算当前可用层：
//   - 媒体层已上报（房主已发布）时，严格以实际上报为准（只推了 1 层就只用这 1 层）；
//   - 尚未发布时，回落到配置里的档位表（客户端可预选，便于进房即生效）。
//
// 结果按高→低排序、去重。
func effectiveAvailable(available []rtc.Layer, configured []rtc.LayerSpec) []rtc.Layer {
	seen := map[rtc.Layer]bool{}
	src := make([]rtc.Layer, 0, len(available)+len(configured))
	if len(available) > 0 {
		src = append(src, available...)
	} else {
		for _, spec := range configured {
			src = append(src, spec.ID)
		}
	}
	for _, l := range src {
		if LayerIndex(l) < 0 || seen[l] {
			continue
		}
		seen[l] = true
	}
	out := make([]rtc.Layer, 0, len(seen))
	for _, l := range layerOrder {
		if seen[l] {
			out = append(out, l)
		}
	}
	return out
}

// nextLowerLayer 返回比当前低一档且在可用层内的层；没有则返回空。
func nextLowerLayer(current rtc.Layer, available []rtc.Layer, configured []rtc.LayerSpec) rtc.Layer {
	avail := effectiveAvailable(available, configured)
	idx := LayerIndex(current)
	if idx < 0 {
		return ""
	}
	for _, l := range avail {
		if LayerIndex(l) > idx {
			return l
		}
	}
	return ""
}

// nextHigherLayer 返回比当前高一档且在可用层内的层；没有则返回空。
func nextHigherLayer(current rtc.Layer, available []rtc.Layer, configured []rtc.LayerSpec) rtc.Layer {
	avail := effectiveAvailable(available, configured)
	idx := LayerIndex(current)
	if idx < 0 {
		return ""
	}
	best := rtc.Layer("")
	for _, l := range avail {
		li := LayerIndex(l)
		if li < idx && (best == "" || li > LayerIndex(best)) {
			best = l
		}
	}
	return best
}

// bitrateOf 返回某档位的目标码率（kbps）；未知返回 0。
func bitrateOf(l rtc.Layer, configured []rtc.LayerSpec) int {
	for _, spec := range configured {
		if spec.ID == l {
			return spec.BitrateKbps
		}
	}
	return 0
}
