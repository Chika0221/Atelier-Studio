//! 動きの計算（時間だけから決まる純粋な関数）。時間の単位は秒。
//!
//! `lib/app/motion.dart` と同じく、位置は少し弾むばね、不透明度と大きさは弾まないばねにする。
//! ばねの値は M3E の expressive スキーム（質量 1）。

/// ばね（剛性と減衰比）。
#[derive(Debug, Clone, Copy)]
pub struct Spring {
    stiffness: f64,
    damping_ratio: f64,
}

/// 位置（fast spatial）。少し行き過ぎてから戻る。
pub const SPATIAL: Spring = Spring {
    stiffness: 800.0,
    damping_ratio: 0.6,
};

/// 不透明度と大きさ（default effects）。弾まない。
pub const EFFECTS: Spring = Spring {
    stiffness: 1600.0,
    damping_ratio: 1.0,
};

/// ばねが落ち着いたとみなすまでの時間。
pub const SETTLE: f64 = 0.45;

impl Spring {
    /// 0 から 1 へ動かし始めて `t` 秒後の位置。[`SETTLE`] 以降は 1。
    pub fn at(self, t: f64) -> f64 {
        if t <= 0.0 {
            return 0.0;
        }
        if t >= SETTLE {
            return 1.0;
        }
        let omega = self.stiffness.sqrt();
        let zeta = self.damping_ratio;
        if zeta >= 1.0 {
            1.0 - (-omega * t).exp() * (1.0 + omega * t)
        } else {
            let damped = omega * (1.0 - zeta * zeta).sqrt();
            let (sin, cos) = (damped * t).sin_cos();
            1.0 - (-zeta * omega * t).exp() * (cos + zeta * omega / damped * sin)
        }
    }
}

/// カードの下へのずれ（px）と不透明度。
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Pose {
    pub offset: f64,
    pub opacity: f64,
}

/// `from` の状態から、定位置（ずれ 0・不透明）へ向かう途中の状態。
pub fn entering(from: Pose, t: f64) -> Pose {
    Pose {
        offset: from.offset * (1.0 - SPATIAL.at(t)),
        opacity: from.opacity + (1.0 - from.opacity) * EFFECTS.at(t),
    }
}

/// 消えるのにかける時間。
pub const LEAVE: f64 = 0.2;

/// `from` の状態から消えていく途中の状態。`sink` はその間に下へ沈む量（px）。
pub fn leaving(from: Pose, t: f64, sink: f64) -> Pose {
    let p = (t / LEAVE).clamp(0.0, 1.0);
    Pose {
        offset: from.offset + sink * p * p,
        opacity: from.opacity * (1.0 - p),
    }
}

/// 図の中心から端まで波が届くのにかかる時間。
const WAVE_TRAVEL: f64 = 0.35;
/// 1か所が明るくなるのにかかる時間。
const WAVE_RISE: f64 = 0.1;
/// 1か所の光が戻るのにかかる時間。
const WAVE_FALL: f64 = 0.45;
/// 波全体の時間。
pub const WAVE: f64 = WAVE_TRAVEL + WAVE_RISE + WAVE_FALL;

/// 波の強さ（0〜1）。`t` は波が始まってからの時間、`distance` は中心からの距離（端が 1）。
///
/// 立ち上がりは速く、戻りはゆるくする。1回だけ光る。
pub fn wave(t: f64, distance: f64) -> f64 {
    let t = t - distance.clamp(0.0, 1.0) * WAVE_TRAVEL;
    if t <= 0.0 {
        0.0
    } else if t < WAVE_RISE {
        let p = t / WAVE_RISE;
        p * p * (3.0 - 2.0 * p)
    } else {
        let left = 1.0 - ((t - WAVE_RISE) / WAVE_FALL).min(1.0);
        left * left
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn samples() -> impl Iterator<Item = f64> {
        (0..1000).map(|i| f64::from(i) / 1000.0)
    }

    #[test]
    fn spatial_overshoots_a_little_and_effects_do_not() {
        let peak = |s: Spring| samples().map(|t| s.at(t)).fold(0.0, f64::max);
        assert!((1.05..1.15).contains(&peak(SPATIAL)), "{}", peak(SPATIAL));
        assert!(peak(EFFECTS) <= 1.0);
        for s in [SPATIAL, EFFECTS] {
            assert_eq!(s.at(0.0), 0.0);
            // 打ち切りの前後で跳ばない
            assert!((s.at(SETTLE - 1e-6) - 1.0).abs() < 0.005);
        }
    }

    #[test]
    fn card_enters_from_below_and_leaves_downward() {
        let start = Pose {
            offset: 44.0,
            opacity: 0.0,
        };
        assert_eq!(entering(start, 0.0), start);
        let rest = entering(start, 1.0);
        assert_eq!((rest.offset, rest.opacity), (0.0, 1.0));
        let gone = leaving(rest, LEAVE, 24.0);
        assert_eq!((gone.offset, gone.opacity), (24.0, 0.0));
        // 消えかけから戻すと、そこから続く
        let half = leaving(rest, LEAVE / 2.0, 24.0);
        assert_eq!(entering(half, 0.0), half);
    }

    #[test]
    fn wave_goes_outward_once() {
        let peak_at = |d| {
            samples()
                .max_by(|a, b| wave(*a, d).total_cmp(&wave(*b, d)))
                .unwrap()
        };
        assert!(peak_at(0.0) < peak_at(0.5) && peak_at(0.5) < peak_at(1.0));
        for d in [0.0, 0.5, 1.0] {
            assert_eq!(wave(0.0, d), 0.0);
            assert_eq!(wave(WAVE + 0.001, d), 0.0);
            // 山は1つ
            let turns = samples()
                .collect::<Vec<_>>()
                .windows(3)
                .filter(|w| wave(w[1], d) > wave(w[0], d) && wave(w[1], d) > wave(w[2], d))
                .count();
            assert_eq!(turns, 1);
        }
    }
}
