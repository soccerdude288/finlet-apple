import simd

// MARK: - Gaze picking
// Pure ray-vs-AABB and cone-snap selection: a direct
// ray hit on a box frame always wins; when the ray threads between boxes,
// a 3° cone forgives the near-miss so kids don't have to aim at DVD-spine
// precision from 3m away. No engine types — the renderer feeds camera
// origin/forward in and gets an itemID out.

public enum StorePicking {

    /// Distance along `direction` (normalized internally, so callers can pass
    /// a raw camera vector) where the ray first meets `box`; nil when the ray
    /// misses or the box lies entirely behind the origin. An origin already
    /// inside the box hits at 0. Slab method with an explicit parallel-axis
    /// branch instead of the divide-through-infinity trick — a zero direction
    /// component against a zero-size slab would otherwise produce 0/0 = NaN
    /// and poison every later comparison.
    public static func rayHit(
        origin: SIMD3<Float>,
        direction: SIMD3<Float>,
        box: StoreBox3
    ) -> Float? {
        let lengthSquared = simd_length_squared(direction)
        guard lengthSquared > 0 else { return nil }
        let dir = direction / lengthSquared.squareRoot()

        var tMin: Float = -.infinity
        var tMax: Float = .infinity
        for axis in 0..<3 {
            let o = origin[axis]
            let d = dir[axis]
            let lo = box.min[axis]
            let hi = box.max[axis]
            if abs(d) < .ulpOfOne {
                // Parallel to this slab: the ray only passes if the origin
                // already sits between the two planes.
                if o < lo || o > hi { return nil }
            } else {
                var t0 = (lo - o) / d
                var t1 = (hi - o) / d
                if t0 > t1 { swap(&t0, &t1) }
                tMin = max(tMin, t0)
                tMax = min(tMax, t1)
                if tMin > tMax { return nil }
            }
        }
        guard tMax >= 0 else { return nil } // box fully behind the origin
        return max(tMin, 0)
    }

    /// The slot the user is looking at, or nil.
    ///
    /// Two passes, strictly ordered so precision is never punished:
    /// 1. Direct hits — the nearest slot whose frame the (normalized) forward
    ///    ray actually pierces within `range`.
    /// 2. Cone snap — only when nothing was pierced: among slot CENTERS within
    ///    `range` of the origin and within `coneDegrees` of the forward ray,
    ///    the smallest angular miss wins (ties broken by nearest center).
    /// Slots behind the origin never match in either pass; a direct hit's
    /// distance is non-negative by construction, and the cone pass requires a
    /// positive projection on forward.
    ///
    /// Both range checks are INCLUSIVE (<=): a box exactly at `pickRange`
    /// is still pickable, so the reticle doesn't flicker on the boundary.
    public static func gazePick(
        origin: SIMD3<Float>,
        forward: SIMD3<Float>,
        slots: [BoxSlot],
        range: Float = StoreWalkParams.pickRange,
        coneDegrees: Float = StoreWalkParams.pickConeDegrees
    ) -> String? {
        let lengthSquared = simd_length_squared(forward)
        guard lengthSquared > 0 else { return nil }
        let dir = forward / lengthSquared.squareRoot()

        // Pass 1: direct hits, nearest first.
        var bestHit: (itemID: String, distance: Float)?
        for slot in slots {
            guard let t = rayHit(origin: origin, direction: dir, box: slot.frame),
                  t <= range else { continue }
            if bestHit == nil || t < bestHit!.distance {
                bestHit = (slot.itemID, t)
            }
        }
        if let hit = bestHit { return hit.itemID }

        // Pass 2: cone snap on centers. Angle via acos of the clamped cosine —
        // float dot products of unit vectors can drift a hair past ±1.
        var bestSnap: (itemID: String, angle: Float, distance: Float)?
        for slot in slots {
            let toCenter = slot.frame.center - origin
            let distance = simd_length(toCenter)
            guard distance > 0, distance <= range else { continue }
            guard simd_dot(toCenter, dir) > 0 else { continue } // behind/beside
            let cosine = simd_clamp(simd_dot(toCenter, dir) / distance, -1, 1)
            let angle = acos(cosine) * 180 / .pi
            guard angle <= coneDegrees else { continue }
            if let current = bestSnap {
                if angle < current.angle
                    || (angle == current.angle && distance < current.distance) {
                    bestSnap = (slot.itemID, angle, distance)
                }
            } else {
                bestSnap = (slot.itemID, angle, distance)
            }
        }
        return bestSnap?.itemID
    }

    // MARK: Column fan (tvOS — one-surface remotes have no free pitch axis)

    /// A shelf-column candidate: a box within the HORIZONTAL aim cone at any
    /// height, with the camera pitch that would center it.
    public struct FanCandidate: Equatable {
        public var itemID: String
        /// Pitch (rad, positive = up) that aims the gaze at the box center.
        public var pitch: Float
        public var distance: Float

        public init(itemID: String, pitch: Float, distance: Float) {
            self.itemID = itemID
            self.pitch = pitch
            self.distance = distance
        }
    }

    /// All slots inside the horizontal cone around `yaw`, IGNORING vertical
    /// angle — the remote can't pitch, so every shelf row in the faced
    /// column is selectable and the camera auto-pitches to the chosen one.
    /// Sorted by pitch ascending (bottom shelf first); ties by distance.
    /// Horizontal angle is measured on the XZ plane only.
    public static func fanColumn(
        origin: SIMD3<Float>,
        yaw: Float,
        slots: [BoxSlot],
        range: Float = StoreWalkParams.pickRange,
        coneDegrees: Float = StoreWalkParams.pickConeDegrees
    ) -> [FanCandidate] {
        let forward = SIMD2<Float>(-sin(yaw), -cos(yaw))
        var candidates: [FanCandidate] = []
        for slot in slots {
            let toCenter = slot.frame.center - origin
            let flat = SIMD2<Float>(toCenter.x, toCenter.z)
            let flatDistance = simd_length(flat)
            guard flatDistance > 0.001 else { continue }
            let distance = simd_length(toCenter)
            guard distance <= range else { continue }
            guard simd_dot(flat, forward) > 0 else { continue } // behind
            let cosine = simd_clamp(simd_dot(flat, forward) / flatDistance, -1, 1)
            let angle = acos(cosine) * 180 / .pi
            guard angle <= coneDegrees else { continue }
            candidates.append(FanCandidate(
                itemID: slot.itemID,
                pitch: atan2(toCenter.y, flatDistance),
                distance: distance
            ))
        }
        return candidates.sorted {
            $0.pitch != $1.pitch ? $0.pitch < $1.pitch : $0.distance < $1.distance
        }
    }

    /// Which fan candidate to highlight: nearest-by-pitch to where the
    /// camera already looks, shifted by `rowBias` (edge-click row stepping),
    /// clamped to the column. Returns nil for an empty column.
    public static func fanChoice(
        candidates: [FanCandidate], currentPitch: Float, rowBias: Int
    ) -> FanCandidate? {
        guard !candidates.isEmpty else { return nil }
        var nearest = 0
        var bestDelta = Float.greatestFiniteMagnitude
        for (index, candidate) in candidates.enumerated() {
            let delta = abs(candidate.pitch - currentPitch)
            if delta < bestDelta {
                bestDelta = delta
                nearest = index
            }
        }
        let index = max(0, min(candidates.count - 1, nearest + rowBias))
        return candidates[index]
    }
}
